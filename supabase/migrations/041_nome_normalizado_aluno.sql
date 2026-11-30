-- ============================================================================
-- 041 — O nome do aluno conta sem acentos, sem maiúsculas e sem espaços a mais
-- ============================================================================
-- O que falhava na 040: a conta era procurada por `upper(btrim(nome))`. Como o
-- nome vem escrito à mão no formulário, "João Silva", "Joao Silva" e
-- "  JOÃO   SILVA " davam três identidades diferentes — e a mesma pessoa
-- recebia duas referências, uma por cada grafia.
--
-- Como:
--
--   1. `normalizar_nome_aluno(text)` — uma função só, imutável (serve para o
--      índice): tira acentos, passa a maiúsculas e colapsa espaços (incluindo
--      o espaço inseparável que o teclado do telemóvel às vezes mete).
--   2. O índice único `ux_alunos_portal_identidade` passa a usar essa forma
--      normalizada: a base deixa de aceitar duas contas para a mesma pessoa.
--   3. `submeter_inscricao_com_conta` procura a conta pela mesma forma. O nome
--      que fica gravado é o que o aluno escreveu (só com os espaços limpos) —
--      normalizar é para comparar, não para apresentar.
--
-- Contas já duplicadas são unidas antes de o índice ser criado: as inscrições
-- passam para a conta mais antiga e as restantes são apagadas. Sem isto o
-- `create unique index` rebentava em bases que já tenham o problema.
-- ============================================================================

-- ---------------------------------------------------------------------------
-- 1. Forma de comparação do nome
-- ---------------------------------------------------------------------------
create or replace function public.normalizar_nome_aluno(p_nome text)
returns text
language sql
immutable
parallel safe
set search_path = public, pg_temp
as $$
  select btrim(
           regexp_replace(
             replace(
               upper(translate(
                 coalesce(p_nome, ''),
                 -- minúsculas acentuadas + maiúsculas acentuadas (mesma ordem
                 -- nos dois lados: translate troca carácter por carácter)
                 'áàâãäåéèêëíìîïóòôõöúùûüçñýÿÁÀÂÃÄÅÉÈÊËÍÌÎÏÓÒÔÕÖÚÙÛÜÇÑÝ',
                 'aaaaaaeeeeiiiiooooouuuucnyyAAAAAAEEEEIIIIOOOOOUUUUCNY')),
               -- espaço inseparável (U+00A0) que vem colado dos telemóveis
               chr(160), ' '),
             '\s+', ' ', 'g'));
$$;

comment on function public.normalizar_nome_aluno(text) is
  'Forma de comparação do nome do aluno: sem acentos, em maiúsculas e com um só espaço entre palavras.';

revoke all on function public.normalizar_nome_aluno(text) from public, anon, authenticated;

-- ---------------------------------------------------------------------------
-- 2. Contas já duplicadas (o problema que a 040 deixou passar) ficam numa só
-- ---------------------------------------------------------------------------
do $$
declare
  v_ids    uuid[];
  v_mantem uuid;
  v_dup    record;
begin
  for v_dup in
    select public.normalizar_nome_aluno(nome_completo) as nome,
           array_agg(id order by criado_em, referencia) as ids
      from public.alunos_portal
     group by 1
    having count(*) > 1
  loop
    v_ids    := v_dup.ids;
    v_mantem := v_ids[1];

    -- As inscrições dos duplicados passam a valer a referência da conta antiga.
    update public.inscricoes i
       set aluno_portal_id = v_mantem
     where i.aluno_portal_id = any(v_ids)
       and i.aluno_portal_id <> v_mantem;

    -- A primeira palavra-passe definida entre eles serve a conta que fica.
    update public.alunos_portal a
       set password_hash = coalesce(
             a.password_hash,
             (select d.password_hash
                from public.alunos_portal d
               where d.id = any(v_ids)
                 and d.password_hash is not null
               order by d.criado_em
               limit 1)),
           atualizado_em = now()
     where a.id = v_mantem;

    delete from public.alunos_portal a
     where a.id = any(v_ids)
       and a.id <> v_mantem;
  end loop;
end $$;

-- ---------------------------------------------------------------------------
-- 3. O índice único passa a comparar o nome normalizado
-- ---------------------------------------------------------------------------
drop index if exists public.ux_alunos_portal_identidade;

create unique index if not exists ux_alunos_portal_identidade
  on public.alunos_portal (telefone, public.normalizar_nome_aluno(nome_completo));

-- ---------------------------------------------------------------------------
-- 4. A inscrição procura a conta pela mesma forma
-- ---------------------------------------------------------------------------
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
  -- Comparar pela forma normalizada; gravar o nome como o aluno escreveu.
  v_nome       text := public.normalizar_nome_aluno(p_nome_completo);
  v_nome_ecra  text := btrim(regexp_replace(coalesce(p_nome_completo, ''), '\s+', ' ', 'g'));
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
     and public.normalizar_nome_aluno(a.nome_completo) = v_nome
   limit 1;

  if v_aluno_id is null then
    perform pg_advisory_xact_lock(hashtext('gerar_referencia_aluno'));

    -- Os três cursos do mesmo formulário podem entrar em paralelo: depois do
    -- lock, a conta criada pelo primeiro já está visível.
    select a.id, a.referencia
      into v_aluno_id, v_referencia
      from public.alunos_portal a
     where a.telefone = v_tel9
       and public.normalizar_nome_aluno(a.nome_completo) = v_nome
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
        (v_referencia, v_nome_ecra, v_tel9, nullif(btrim(p_email), ''),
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
  'Inscrição no site com conta do aluno: cria a inscrição pela submeter_inscricao_publica e devolve a referência única (nome comparado sem acentos nem maiúsculas).';

revoke all on function public.submeter_inscricao_com_conta(text, text, date, text, text, text, uuid, public.turno, text)
  from public, authenticated;
grant execute on function public.submeter_inscricao_com_conta(text, text, date, text, text, text, uuid, public.turno, text)
  to anon, authenticated;
