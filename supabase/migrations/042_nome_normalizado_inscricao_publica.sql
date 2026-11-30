-- ============================================================================
-- 042 — Duplicado e limite de 3 cursos comparam o nome normalizado
-- ============================================================================
-- A 041 normalizou a conta do aluno (referência única), mas as duas regras da
-- inscrição continuavam a comparar `upper(btrim(nome))`. Resultado: com
-- "João Silva" a 2.ª inscrição e depois "Joao Silva", a RPC não reconhecia o
-- mesmo aluno — deixava repetir o mesmo curso e não contava o curso para o
-- limite de 3.
--
-- Aqui as duas verificações de `submeter_inscricao_publica` passam a usar
-- `public.normalizar_nome_aluno` (041) dos dois lados: o nome que chega do
-- formulário e o nome gravado na inscrição. O BI continua a funcionar como
-- identidade alternativa, como antes.
--
-- Esta migração traz a versão da função para bases COM edições (032/036) —
-- é a que produção usa. A 043 traz a mesma correcção para bases sem a tabela
-- `edicoes` (o banco de ensaio dos testes não aplica as 032/036), e cada uma
-- só corre no ambiente que lhe corresponde.
-- ============================================================================

do $guarda$
begin
  -- Sem `edicoes` a versão certa é a da 043.
  if to_regclass('public.edicoes') is null then
    return;
  end if;

  execute $def$
    create or replace function public.submeter_inscricao_publica(
      p_nome_completo      text default null,
      p_numero_bi          text default null,
      p_data_nascimento    date default null,
      p_genero             text default null,
      p_email              text default null,
      p_telefone_whatsapp  text default null,
      p_curso_id           uuid default null,
      p_turno_pretendido   public.turno default null
    )
    returns table (numero_inscricao text, inscricao_id uuid)
    language plpgsql
    security definer
    set search_path = public, pg_temp
    as $corpo$
    declare
      v_id       uuid;
      v_seq      bigint;
      v_ano      integer := extract(year from now())::int;
      v_numero   text;
      v_origem   text;
      v_bi       text := nullif(upper(btrim(coalesce(p_numero_bi, ''))), '');
      v_nome     text := public.normalizar_nome_aluno(p_nome_completo);
      v_tel      text := regexp_replace(coalesce(p_telefone_whatsapp, ''), '\D', '', 'g');
      v_activas  integer;
      v_edicao   uuid;
      v_turma    uuid;
    begin
      -- Limites de tamanho (anti-abuso: strings gigantes nunca tocam a BD)
      if length(coalesce(p_nome_completo, '')) > 200
         or length(coalesce(p_numero_bi, '')) > 32
         or length(coalesce(p_telefone_whatsapp, '')) > 32
         or length(coalesce(p_email, '')) > 254
         or (p_genero is not null and length(p_genero) > 16)
         or (p_data_nascimento is not null
             and (p_data_nascimento > current_date or p_data_nascimento < date '1900-01-01')) then
        return query select null::text, null::uuid;
        return;
      end if;

      -- Obrigatórios: nome, telefone e curso/turno.
      if v_nome = ''
         or nullif(btrim(p_telefone_whatsapp), '') is null
         or p_curso_id is null
         or p_turno_pretendido is null then
        return query select null::text, null::uuid;
        return;
      end if;

      -- Barreira anti-abuso: no máximo 5 submissões do mesmo telemóvel em 30
      -- minutos. Um candidato aos 3 cursos usa 3; um script não enche a lista.
      if exists (
        select 1
          from public.inscricoes i
         where regexp_replace(coalesce(i.telefone_whatsapp, ''), '\D', '', 'g') = v_tel
           and i.created_at > now() - interval '30 minutes'
        having count(*) >= 5
      ) then
        raise exception
          'Recebemos vários pedidos deste número. Aguarde 30 minutos ou inscreva-se na secretaria.'
          using errcode = 'check_violation';
      end if;

      -- Limite de 3 cursos activos por aluno — identidade: BI OU nome+celular,
      -- com o nome comparado na forma normalizada (sem acentos/maiúsculas).
      select count(distinct i.curso_id)
        into v_activas
        from public.inscricoes i
       where i.estado <> 'rejeitado'
         and (
               (v_bi is not null and upper(btrim(i.numero_bi)) = v_bi)
            or (v_tel <> ''
                and public.normalizar_nome_aluno(i.nome_completo) = v_nome
                and regexp_replace(coalesce(i.telefone_whatsapp, ''), '\D', '', 'g') = v_tel)
             );

      if v_activas >= 3 then
        raise exception
          'Limite de inscrições atingido: cada aluno pode inscrever-se no máximo 3 cursos em simultâneo.'
          using errcode = 'check_violation';
      end if;

      -- Mesmo aluno no mesmo curso, enquanto activo: duplicado.
      if exists (
        select 1
          from public.inscricoes i
         where i.estado <> 'rejeitado'
           and i.curso_id = p_curso_id
           and (
                 (v_bi is not null and upper(btrim(i.numero_bi)) = v_bi)
              or (v_tel <> ''
                  and v_nome <> ''
                  and public.normalizar_nome_aluno(i.nome_completo) = v_nome
                  and regexp_replace(coalesce(i.telefone_whatsapp, ''), '\D', '', 'g') = v_tel)
               )
      ) then
        raise exception
          'Já existe uma inscrição activa deste aluno para este curso.'
          using errcode = 'check_violation';
      end if;

      -- Curso activo
      if not exists (select 1 from public.cursos c where c.id = p_curso_id and c.ativo) then
        return query select null::text, null::uuid;
        return;
      end if;

      -- Edição anunciada no site (a próxima a começar). Sem turma compatível,
      -- a inscrição fica sem turma — nunca se inventa uma turma cheia.
      select ei.id into v_edicao from public.edicao_inscricoes() ei;

      if v_edicao is not null then
        select t.id
          into v_turma
          from public.turmas t
         where t.curso_id = p_curso_id
           and t.turno = p_turno_pretendido
           and t.edicao_id = v_edicao
         order by (t.vagas_preenchidas < t.limite_vagas) desc, t.nome_turma
         limit 1;
      end if;

      perform pg_advisory_xact_lock(hashtext('gerar_numero_inscricao'));

      select coalesce(
               max(nullif(regexp_replace(i.numero_inscricao, '^INS-[0-9]{4}-', ''), '')::bigint),
               0
             ) + 1
        into v_seq
        from public.inscricoes i
       where i.numero_inscricao like 'INS-' || v_ano || '-%';

      v_numero := format('INS-%s-%s', v_ano, lpad(v_seq::text, 6, '0'));

      -- Quem está a registar decide a origem: staff = presencial, visitante = online.
      v_origem := case when public.eh_staff() then 'presencial' else 'online' end;

      insert into public.inscricoes
        (numero_inscricao, nome_completo, numero_bi, data_nascimento, genero,
         email, telefone_whatsapp, curso_id, turno_pretendido, turma_id, edicao_id,
         estado, origem)
      values
        (v_numero, btrim(p_nome_completo), v_bi, p_data_nascimento, nullif(btrim(p_genero), ''),
         nullif(btrim(p_email), ''), btrim(p_telefone_whatsapp), p_curso_id, p_turno_pretendido,
         v_turma, v_edicao, 'pendente', v_origem)
      returning id into v_id;

      return query select v_numero, v_id;
    end;
    $corpo$;
  $def$;

  execute $c$
    comment on function public.submeter_inscricao_publica(text, text, date, text, text, text, uuid, public.turno) is
      'Inscrição pública: limite de 3 cursos e duplicado por BI ou nome+telemóvel, com o nome comparado sem acentos nem maiúsculas.'
  $c$;

  execute $g$
    revoke all on function public.submeter_inscricao_publica(text, text, date, text, text, text, uuid, public.turno)
      from public, authenticated
  $g$;

  execute $g$
    grant execute on function public.submeter_inscricao_publica(text, text, date, text, text, text, uuid, public.turno)
      to anon, authenticated
  $g$;
end $guarda$;
