-- ============================================================================
-- 039 — Portal público do candidato: estado, documentos e notas
-- ============================================================================
-- O site público já devolve o número de inscrição no fim do formulário, mas a
-- partir daí o candidato não tem como saber nada sem telefonar. Esta migração
-- cria a consulta que o site usa:
--
--   · IDENTIDADE — número de inscrição (ou número de estudante, depois da
--     matrícula) + um segundo factor: o BI indicado ou o telemóvel da
--     inscrição. O BI passou a ser opcional na 024, por isso o telefone também
--     serve; o número de inscrição é sequencial e, sozinho, não é segredo.
--
--   · O QUE DEVOLVE — estado da inscrição e motivo de rejeição, curso, turno,
--     turma atribuída, documentos recebidos/validados/em falta. Nunca URLs de
--     ficheiros nem dados de terceiros.
--
--   · NOTAS — só os itens cuja pauta o formador já FECHOU (`pautas.estado =
--     'fechada'`). É a mesma regra do portal dos formadores: enquanto a pauta
--     está aberta, a nota ainda pode mudar e o aluno não a vê. A nota final só
--     aparece quando todos os itens do curso estão fechados e lançados.
--
--   · TRAVÃO A TENTATIVAS — 5 falhas seguidas no mesmo número bloqueiam a
--     consulta 15 minutos, para o BI/telefone não ser testado à força.
--
-- Tudo continua fechado a `anon`: o portal fala por RPC `security definer`
-- (a mesma barreira da 036), sem `select` directo a `inscricoes`, `notas` ou
-- `documentos_inscricao`.
-- ============================================================================

-- ---------------------------------------------------------------------------
-- 1. Travão a tentativas (chave = número, em maiúsculas)
-- ---------------------------------------------------------------------------
create table if not exists public.portal_tentativas (
  chave         text primary key,
  falhas        integer not null default 0,
  bloqueado_ate timestamptz,
  updated_at    timestamptz not null default now()
);

comment on table public.portal_tentativas is
  'Tentativas falhadas de consulta pública por número de inscrição. Sem acesso directo para anon/authenticated.';

alter table public.portal_tentativas enable row level security;

revoke all on public.portal_tentativas from anon, authenticated;

create index if not exists idx_portal_tentativas_updated
  on public.portal_tentativas (updated_at);

-- ---------------------------------------------------------------------------
-- 2. Consulta pública
-- ---------------------------------------------------------------------------
create or replace function public.portal_publico(
  p_numero        text,
  p_identificador text
)
returns jsonb
language plpgsql
security definer
set search_path = public, pg_temp
as $$
declare
  v_numero    text := upper(btrim(coalesce(p_numero, '')));
  v_id        text := btrim(coalesce(p_identificador, ''));
  v_bi        text := upper(btrim(coalesce(p_identificador, '')));
  v_digitos   text := regexp_replace(coalesce(p_identificador, ''), '[^0-9]', '', 'g');
  v_tel       text;
  v_bloqueio  timestamptz;
  v_falhas    integer;
  v_insc      record;
  v_aluno     record;
  v_docs      jsonb;
  v_notas     jsonb;
  v_total     integer := 0;
  v_pendentes integer := 0;
  v_resumo    record;
  v_resumo_json jsonb;
begin
  -- Nada de strings gigantes a chegar às tabelas.
  if length(v_numero) > 40 or length(v_id) > 64 then
    return jsonb_build_object('ok', false, 'motivo', 'dados');
  end if;

  -- Telemóvel: compara os últimos 9 dígitos, para "+258 84…" e "84…" darem o
  -- mesmo. `[^0-9]` em vez de '\D': dentro de um literal SQL o '\D' é
  -- ambíguo e a barra dupla não remove nada (ver 036).
  if length(v_digitos) between 9 and 13 then
    v_tel := right(v_digitos, 9);
  end if;

  if v_numero = '' or (v_bi = '' and v_tel is null) then
    return jsonb_build_object('ok', false, 'motivo', 'dados');
  end if;

  select t.bloqueado_ate into v_bloqueio
    from public.portal_tentativas t
   where t.chave = v_numero;

  if v_bloqueio is not null and v_bloqueio > now() then
    return jsonb_build_object('ok', false, 'motivo', 'bloqueado');
  end if;

  -- A inscrição: pelo número de inscrição ou pelo número de estudante (quem
  -- já foi matriculado costuma usar o segundo), sempre com o segundo factor.
  select i.id,
         i.numero_inscricao,
         i.nome_completo,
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
   where (
           upper(i.numero_inscricao) = v_numero
        or exists (
             select 1
               from public.alunos_matriculados am
              where am.inscricao_id = i.id
                and upper(am.numero_estudante) = v_numero
           )
         )
     and (
           (v_tel is not null
            and right(regexp_replace(coalesce(i.telefone_whatsapp, ''), '[^0-9]', '', 'g'), 9) = v_tel)
        or (v_bi <> '' and upper(coalesce(i.numero_bi, '')) = v_bi)
         )
   limit 1;

  if not found then
    -- A tentativa falhada que está a acontecer conta: 5 seguidas bloqueiam.
    insert into public.portal_tentativas (chave, falhas, bloqueado_ate, updated_at)
    values (v_numero, 1, null, now())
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

    return jsonb_build_object('ok', false, 'motivo', 'nao_encontrado');
  end if;

  -- Consulta certa: o contador deste número volta a zero.
  delete from public.portal_tentativas where chave = v_numero;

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
    'ok', true,
    'inscricao', jsonb_build_object(
      'numero',          v_insc.numero_inscricao,
      'nome',            v_insc.nome_completo,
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
               end
    ),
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

comment on function public.portal_publico(text, text) is
  'Portal público: estado da inscrição, documentos e notas publicadas (pauta fechada) para número + BI/telemóvel.';

revoke all on function public.portal_publico(text, text) from public, authenticated;
grant execute on function public.portal_publico(text, text) to anon, authenticated;
