-- ============================================================================
-- 040 — Um aluno, uma referência; consulta com palavra-passe
-- ============================================================================
-- Pedido da instituição (2026-11-30):
--
--   · "quando o aluno se inscrever ele deve receber uma única referência, que
--     vale para todos os cursos que ele fizer";
--   · "reduza os caracteres e mantenha somente números: ano + número do aluno
--     no sistema (2026 + 0001, 0010, 0200…)";
--   · "o sistema de consulta deve exigir essa referência e uma palavra-passe
--     definida pelo próprio aluno" — o BI/telemóvel servia de segundo factor e
--     deixava qualquer pessoa com o número testar dados alheios;
--   · "Esqueceu a palavra-passe?" — recuperação com referência + telemóvel.
--
-- Como:
--
--   1. `alunos_portal` — uma conta por pessoa (nome + telemóvel), com a
--      referência numérica `AAAANNNN` e o hash da palavra-passe (bcrypt do
--      pgcrypto, o mesmo das contas do painel).
--   2. `inscricoes.aluno_portal_id` — os três cursos da mesma pessoa apontam
--      para a mesma referência. A conta NÃO substitui `alunos_matriculados`:
--      matrícula continua a ser um acto da secretaria.
--   3. `submeter_inscricao_com_conta` — a RPC que o site passa a usar. Não
--      repete nenhuma regra da inscrição: chama a `submeter_inscricao_publica`
--      (edição anunciada, limite de 3 cursos, duplicado, barreira por
--      telemóvel) e acrescenta a conta e a referência. O painel e a importação
--      continuam a chamar a RPC antiga, sem conta.
--   4. `portal_publico(referência, palavra-passe)` devolve TODAS as inscrições
--      da conta — estado, documentos e notas de cada curso.
--   5. `portal_recuperar(referência, telemóvel, nova palavra-passe)` é o
--      "Esqueceu a palavra-passe?".
--
-- A referência é sequencial e adivinhável: quem protege a conta é a
-- palavra-passe. O travão da 039 (5 falhas seguidas → 15 minutos) passa a
-- valer para a referência, tanto na consulta como na recuperação.
--
-- A conta continua fechada a `anon`: só as RPCs `security definer` lhe tocam.
-- ============================================================================

-- ---------------------------------------------------------------------------
-- 1. Conta do aluno no site
-- ---------------------------------------------------------------------------
create table if not exists public.alunos_portal (
  id            uuid primary key default gen_random_uuid(),
  referencia    text not null unique,
  nome_completo text not null,
  -- Últimos 9 dígitos: "+258 84 777 6666" e "847776666" são o mesmo número.
  telefone      text not null,
  email         text,
  -- NULL = conta criada pela secretaria, ainda sem palavra-passe. Quem a
  -- definir (na inscrição seguinte ou no "Esqueceu a palavra-passe?").
  password_hash text,
  criado_em     timestamptz not null default now(),
  atualizado_em timestamptz not null default now()
);

comment on table public.alunos_portal is
  'Conta do aluno no site público: referência numérica (ano + sequência) e palavra-passe. Só acessível por RPC.';
comment on column public.alunos_portal.referencia is
  'AAAANNNN — ano da primeira inscrição + número do aluno nesse ano (20260001, 20260002…).';
comment on column public.alunos_portal.password_hash is
  'Hash bcrypt (pgcrypto). NULL enquanto o aluno não definir uma palavra-passe.';

alter table public.alunos_portal enable row level security;
revoke all on public.alunos_portal from anon, authenticated;

-- Uma pessoa = nome + telemóvel, a mesma identidade que a 024 usa no limite de
-- 3 cursos. Dois irmãos com o mesmo telefone continuam a ser duas contas.
create unique index if not exists ux_alunos_portal_identidade
  on public.alunos_portal (telefone, upper(nome_completo));

-- ---------------------------------------------------------------------------
-- 2. A inscrição aponta para a conta (uma conta, vários cursos)
-- ---------------------------------------------------------------------------
alter table public.inscricoes
  add column if not exists aluno_portal_id uuid
    references public.alunos_portal(id) on delete set null;

comment on column public.inscricoes.aluno_portal_id is
  'Conta do aluno no site (referência única). NULL em inscrições feitas na secretaria.';

create index if not exists idx_inscricoes_aluno_portal
  on public.inscricoes (aluno_portal_id);

-- ---------------------------------------------------------------------------
-- 3. Travão a tentativas, partilhado pela consulta e pela recuperação
-- ---------------------------------------------------------------------------
create or replace function public.portal_registar_falha(p_chave text)
returns void
language sql
security definer
set search_path = public, pg_temp
as $$
  insert into public.portal_tentativas (chave, falhas, bloqueado_ate, updated_at)
  values (p_chave, 1, null, now())
  on conflict (chave) do update
     set falhas = case
                    when portal_tentativas.falhas + 1 >= 5 then 0
                    else portal_tentativas.falhas + 1
                  end,
         bloqueado_ate = case
                           when portal_tentativas.falhas + 1 >= 5
                             then now() + interval '15 minutes'
                           else portal_tentativas.bloqueado_ate
                         end,
         updated_at = now();

  -- Limpeza barata: o registo de tentativas não precisa de história.
  delete from public.portal_tentativas
   where updated_at < now() - interval '1 day';
$$;

comment on function public.portal_registar_falha(text) is
  'Conta uma falha de consulta/recuperação; 5 seguidas bloqueiam 15 minutos. Uso interno das RPCs do portal.';

revoke all on function public.portal_registar_falha(text) from public, anon, authenticated;

-- ---------------------------------------------------------------------------
-- 4. Inscrição no site: a RPC de sempre + conta e referência
-- ---------------------------------------------------------------------------
-- As regras da inscrição (edição anunciada, limite de 3 cursos, duplicado,
-- barreira por telemóvel) continuam num sítio só: `submeter_inscricao_publica`.
-- Esta função acrescenta o que a 040 traz — a conta do aluno e a referência —
-- e é a que o site público chama. O painel e a importação não mudam.
create or replace function public.submeter_inscricao_com_conta(
  p_nome_completo      text default null,
  p_numero_bi          text default null,
  p_data_nascimento    date default null,
  p_genero             text default null,
  p_email              text default null,
  p_telefone_whatsapp  text default null,
  p_curso_id           uuid default null,
  p_turno_pretendido   public.turno default null,
  p_password           text default null
)
returns table (numero_inscricao text, inscricao_id uuid, referencia text)
language plpgsql
security definer
set search_path = public, pg_temp
as $$
declare
  v_nome       text := upper(btrim(coalesce(p_nome_completo, '')));
  v_tel9       text := right(regexp_replace(coalesce(p_telefone_whatsapp, ''), '[^0-9]', '', 'g'), 9);
  v_pass       text := coalesce(p_password, '');
  v_ano        integer := extract(year from now())::int;
  v_numero     text;
  v_id         uuid;
  v_aluno_id   uuid;
  v_referencia text;
  v_ref_seq    bigint;
begin
  -- Palavra-passe, quando vem: bcrypt só guarda 72 bytes e 6 caracteres é o
  -- mínimo que o site pede.
  if length(v_pass) > 72 or (v_pass <> '' and length(v_pass) < 6) then
    return query select null::text, null::uuid, null::text;
    return;
  end if;

  if v_nome = '' or v_tel9 = '' then
    return query select null::text, null::uuid, null::text;
    return;
  end if;

  -- A inscrição em si: mesma RPC de sempre, com as mensagens de erro dela
  -- (limite, duplicado, barreira) a chegar tal e qual ao candidato.
  select r.numero_inscricao, r.inscricao_id
    into v_numero, v_id
    from public.submeter_inscricao_publica(
           p_nome_completo, p_numero_bi, p_data_nascimento, p_genero, p_email,
           p_telefone_whatsapp, p_curso_id, p_turno_pretendido) r;

  if v_id is null then
    return query select null::text, null::uuid, null::text;
    return;
  end if;

  -- -------------------------------------------------------------------------
  -- A conta do aluno: uma referência por pessoa, mesmo com 3 cursos
  -- -------------------------------------------------------------------------
  select a.id, a.referencia
    into v_aluno_id, v_referencia
    from public.alunos_portal a
   where a.telefone = v_tel9
     and upper(btrim(a.nome_completo)) = v_nome
   limit 1;

  if v_aluno_id is null then
    perform pg_advisory_xact_lock(hashtext('gerar_referencia_aluno'));

    -- Os três cursos do mesmo formulário podem entrar em paralelo: depois do
    -- lock, a conta criada pelo primeiro já está visível.
    select a.id, a.referencia
      into v_aluno_id, v_referencia
      from public.alunos_portal a
     where a.telefone = v_tel9
       and upper(btrim(a.nome_completo)) = v_nome
     limit 1;

    if v_aluno_id is null then
      select coalesce(max(nullif(substring(a.referencia from 5), '')::bigint), 0) + 1
        into v_ref_seq
        from public.alunos_portal a
       where a.referencia like v_ano::text || '%';

      v_referencia := format('%s%s', v_ano, lpad(v_ref_seq::text, 4, '0'));

      insert into public.alunos_portal
        (referencia, nome_completo, telefone, email, password_hash)
      values
        (v_referencia, btrim(p_nome_completo), v_tel9, nullif(btrim(p_email), ''),
         case when v_pass <> ''
              then extensions.crypt(v_pass, extensions.gen_salt('bf'))
              else null
         end)
      returning id into v_aluno_id;
    end if;
  end if;

  -- Quem já tem conta mas ainda não tem palavra-passe (inscrição feita na
  -- secretaria) define-a agora. Uma palavra-passe existente nunca é trocada
  -- por aqui — isso é o "Esqueceu a palavra-passe?".
  if v_pass <> '' then
    update public.alunos_portal a
       set password_hash = extensions.crypt(v_pass, extensions.gen_salt('bf')),
           atualizado_em = now()
     where a.id = v_aluno_id
       and a.password_hash is null;
  end if;

  update public.inscricoes i
     set aluno_portal_id = v_aluno_id
   where i.id = v_id;

  return query select v_numero, v_id, v_referencia;
end;
$$;

comment on function public.submeter_inscricao_com_conta(text, text, date, text, text, text, uuid, public.turno, text) is
  'Inscrição no site com conta do aluno: cria a inscrição pela submeter_inscricao_publica e devolve a referência única.';

revoke all on function public.submeter_inscricao_com_conta(text, text, date, text, text, text, uuid, public.turno, text)
  from public, authenticated;
grant execute on function public.submeter_inscricao_com_conta(text, text, date, text, text, text, uuid, public.turno, text)
  to anon, authenticated;

-- ---------------------------------------------------------------------------
-- 5. Ficha de uma inscrição (estado, documentos e notas)
-- ---------------------------------------------------------------------------
-- Chamada só por `portal_publico`; o `execute` fica com o dono da função.
create or replace function public.ficha_portal_inscricao(p_inscricao_id uuid)
returns jsonb
language plpgsql
security definer
set search_path = public, pg_temp
as $$
declare
  v_insc        record;
  v_aluno       record;
  v_docs        jsonb;
  v_notas       jsonb;
  v_total       integer := 0;
  v_pendentes   integer := 0;
  v_resumo      record;
  v_resumo_json jsonb;
begin
  select i.id,
         i.numero_inscricao,
         i.estado::text as estado,
         i.motivo_rejeicao,
         i.created_at,
         i.curso_id,
         i.turno_pretendido::text as turno,
         i.turma_id,
         c.nome   as curso,
         c.codigo as curso_codigo,
         t.nome_turma,
         t.turno::text as turma_turno,
         t.ano_lectivo
    into v_insc
    from public.inscricoes i
    join public.cursos c on c.id = i.curso_id
    left join public.turmas t on t.id = i.turma_id
   where i.id = p_inscricao_id;

  if not found then
    return null;
  end if;

  -- Documentos: só tipo, estado e a nota escrita pelo próprio candidato.
  select coalesce(
           jsonb_agg(
             jsonb_build_object(
               'tipo',         d.tipo_documento::text,
               'validado',     d.estado_validacao,
               'tem_ficheiro', d.url_ficheiro is not null,
               'texto',        d.texto,
               'criado_em',    d.created_at
             )
             order by d.created_at
           ),
           '[]'::jsonb
         )
    into v_docs
    from public.documentos_inscricao d
   where d.inscricao_id = v_insc.id;

  -- Matrícula: a ponte para as notas.
  select am.id,
         am.numero_estudante,
         am.estado_aluno::text as estado_aluno,
         am.data_matricula,
         am.turma_id,
         t.nome_turma,
         t.turno::text as turma_turno
    into v_aluno
    from public.alunos_matriculados am
    join public.turmas t on t.id = am.turma_id
   where am.inscricao_id = v_insc.id;

  if v_aluno.id is not null then
    select count(*)::int
      into v_total
      from public.avaliacoes av
     where av.curso_id = v_insc.curso_id
       and av.ativo;

    -- Notas publicadas = itens com pauta FECHADA nesta turma.
    select coalesce(
             jsonb_agg(
               jsonb_build_object(
                 'item',        av.nome,
                 'tipo',        av.tipo::text,
                 'peso',        av.peso,
                 'nota_maxima', av.nota_maxima,
                 'nota',        n.nota,
                 'data',        n.data_avaliacao
               )
               order by av.ordem, av.nome
             ),
             '[]'::jsonb
           )
      into v_notas
      from public.avaliacoes av
      join public.pautas p
        on p.avaliacao_id = av.id
       and p.turma_id = v_aluno.turma_id
       and p.estado = 'fechada'
      left join public.notas n
        on n.aluno_id = v_aluno.id
       and n.avaliacao_id = av.id
     where av.curso_id = v_insc.curso_id
       and av.ativo;

    select count(*)::int
      into v_pendentes
      from public.avaliacoes av
     where av.curso_id = v_insc.curso_id
       and av.ativo
       and not exists (
             select 1
               from public.pautas p
              where p.turma_id = v_aluno.turma_id
                and p.avaliacao_id = av.id
                and p.estado = 'fechada'
           );

    -- A nota final vem da vista (fórmula única, 015) e só sai daqui quando
    -- todos os itens estão fechados e lançados.
    if v_total > 0 and v_pendentes = 0 then
      select r.media_avaliacoes, r.nota_exame, r.nota_final,
             r.avaliacao_completa, r.aprovado
        into v_resumo
        from public.notas_resumo_aluno r
       where r.aluno_id = v_aluno.id;

      if v_resumo.avaliacao_completa is true then
        v_resumo_json := jsonb_build_object(
          'media',    v_resumo.media_avaliacoes,
          'exame',    v_resumo.nota_exame,
          'final',    v_resumo.nota_final,
          'aprovado', v_resumo.aprovado
        );
      end if;
    end if;
  end if;

  return jsonb_build_object(
    'numero',          v_insc.numero_inscricao,
    'curso',           v_insc.curso,
    'curso_codigo',    v_insc.curso_codigo,
    'turno',           v_insc.turno,
    'estado',          v_insc.estado,
    'motivo_rejeicao', v_insc.motivo_rejeicao,
    'criada_em',       v_insc.created_at,
    'turma', case
               when v_insc.turma_id is null then null
               else jsonb_build_object(
                      'nome', v_insc.nome_turma,
                      'turno', v_insc.turma_turno,
                      'ano', v_insc.ano_lectivo)
             end,
    'documentos', coalesce(v_docs, '[]'::jsonb),
    'aluno', case
               when v_aluno.id is null then null
               else jsonb_build_object(
                      'numero_estudante', v_aluno.numero_estudante,
                      'estado',           v_aluno.estado_aluno,
                      'matriculado_em',   v_aluno.data_matricula,
                      'turma',            v_aluno.nome_turma,
                      'turno',            v_aluno.turma_turno)
             end,
    'notas', case
               when v_aluno.id is null then null
               else jsonb_build_object(
                      'total',     v_total,
                      'pendentes', v_pendentes,
                      'liberadas', coalesce(v_notas, '[]'::jsonb),
                      'resumo', v_resumo_json)
             end
  );
end;
$$;

comment on function public.ficha_portal_inscricao(uuid) is
  'Ficha de uma inscrição para o portal do aluno (estado, documentos, notas). Uso interno de portal_publico.';

revoke all on function public.ficha_portal_inscricao(uuid) from public, anon, authenticated;

-- ---------------------------------------------------------------------------
-- 6. Consulta: referência + palavra-passe, todas as inscrições
-- ---------------------------------------------------------------------------
-- Os nomes dos argumentos mudam (BI/telemóvel → palavra-passe), e o PostgreSQL
-- não deixa renomear parâmetros num `create or replace`: apaga-se e recria-se.
drop function if exists public.portal_publico(text, text);

create or replace function public.portal_publico(
  p_referencia text,
  p_password   text
)
returns jsonb
language plpgsql
security definer
set search_path = public, pg_temp
as $$
declare
  v_ref      text := regexp_replace(coalesce(p_referencia, ''), '[^0-9]', '', 'g');
  v_pass     text := coalesce(p_password, '');
  v_bloqueio timestamptz;
  v_aluno    record;
  v_valida   boolean := false;
  v_fichas   jsonb;
begin
  -- Nada de strings gigantes a chegar às tabelas.
  if length(coalesce(p_referencia, '')) > 40 or length(v_pass) > 128 then
    return jsonb_build_object('ok', false, 'motivo', 'dados');
  end if;

  if length(v_ref) < 6 or length(v_ref) > 12 or v_pass = '' then
    return jsonb_build_object('ok', false, 'motivo', 'dados');
  end if;

  select t.bloqueado_ate into v_bloqueio
    from public.portal_tentativas t
   where t.chave = v_ref;

  if v_bloqueio is not null and v_bloqueio > now() then
    return jsonb_build_object('ok', false, 'motivo', 'bloqueado');
  end if;

  select a.id, a.referencia, a.nome_completo, a.telefone, a.password_hash
    into v_aluno
    from public.alunos_portal a
   where a.referencia = v_ref;

  if v_aluno.id is not null and v_aluno.password_hash is not null then
    v_valida := extensions.crypt(v_pass, v_aluno.password_hash) = v_aluno.password_hash;
  end if;

  -- Referência inexistente, conta sem palavra-passe e palavra-passe errada
  -- respondem o mesmo: não se revela que referências existem.
  if not v_valida then
    perform public.portal_registar_falha(v_ref);
    return jsonb_build_object('ok', false, 'motivo', 'nao_encontrado');
  end if;

  -- Consulta certa: o contador desta referência volta a zero.
  delete from public.portal_tentativas where chave = v_ref;

  select coalesce(jsonb_agg(f.ficha order by f.criada_em desc), '[]'::jsonb)
    into v_fichas
    from (
      select public.ficha_portal_inscricao(i.id) as ficha, i.created_at as criada_em
        from public.inscricoes i
       where i.aluno_portal_id = v_aluno.id
    ) f;

  return jsonb_build_object(
    'ok', true,
    'aluno', jsonb_build_object(
      'referencia', v_aluno.referencia,
      'nome',       v_aluno.nome_completo,
      'telefone',   v_aluno.telefone
    ),
    'inscricoes', coalesce(v_fichas, '[]'::jsonb)
  );
end;
$$;

comment on function public.portal_publico(text, text) is
  'Portal público: referência + palavra-passe devolvem todas as inscrições do aluno (estado, documentos e notas publicadas).';

revoke all on function public.portal_publico(text, text) from public, authenticated;
grant execute on function public.portal_publico(text, text) to anon, authenticated;

-- ---------------------------------------------------------------------------
-- 7. Esqueceu a palavra-passe? Referência + telemóvel definem uma nova
-- ---------------------------------------------------------------------------
create or replace function public.portal_recuperar(
  p_referencia    text,
  p_telefone      text,
  p_nova_password text
)
returns jsonb
language plpgsql
security definer
set search_path = public, pg_temp
as $$
declare
  v_ref      text := regexp_replace(coalesce(p_referencia, ''), '[^0-9]', '', 'g');
  v_tel      text := right(regexp_replace(coalesce(p_telefone, ''), '[^0-9]', '', 'g'), 9);
  v_nova     text := coalesce(p_nova_password, '');
  v_bloqueio timestamptz;
  v_aluno    record;
begin
  if length(coalesce(p_referencia, '')) > 40
     or length(coalesce(p_telefone, '')) > 32
     or length(v_nova) > 72 then
    return jsonb_build_object('ok', false, 'motivo', 'dados');
  end if;

  if length(v_ref) < 6 or length(v_ref) > 12
     or length(v_tel) < 8
     or length(v_nova) < 6 then
    return jsonb_build_object('ok', false, 'motivo', 'dados');
  end if;

  select t.bloqueado_ate into v_bloqueio
    from public.portal_tentativas t
   where t.chave = v_ref;

  if v_bloqueio is not null and v_bloqueio > now() then
    return jsonb_build_object('ok', false, 'motivo', 'bloqueado');
  end if;

  select a.id, a.telefone
    into v_aluno
    from public.alunos_portal a
   where a.referencia = v_ref;

  if v_aluno.id is null or v_aluno.telefone <> v_tel then
    perform public.portal_registar_falha(v_ref);
    return jsonb_build_object('ok', false, 'motivo', 'nao_encontrado');
  end if;

  update public.alunos_portal a
     set password_hash = extensions.crypt(v_nova, extensions.gen_salt('bf')),
         atualizado_em = now()
   where a.id = v_aluno.id;

  delete from public.portal_tentativas where chave = v_ref;

  return jsonb_build_object('ok', true);
end;
$$;

comment on function public.portal_recuperar(text, text, text) is
  'Esqueceu a palavra-passe: referência + telemóvel definem uma nova palavra-passe (travão de 5 falhas/15 min).';

revoke all on function public.portal_recuperar(text, text, text) from public, authenticated;
grant execute on function public.portal_recuperar(text, text, text) to anon, authenticated;
