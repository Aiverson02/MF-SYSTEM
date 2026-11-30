-- ============================================================================
-- 044 — O BI entra com duas fotos: frente e verso
-- ============================================================================
-- Pedido da instituição (2026-11-30): na inscrição, o BI é entregue com a foto
-- da frente e a da parte de trás. Até aqui só existia o tipo `bi` (uma foto).
--
-- O verso passa a ser um tipo de documento próprio (`bi_verso`), ao lado de
-- `bi` (frente) — assim a secretaria valida os dois separadamente e o portal do
-- aluno mostra claramente qual falta. Nada muda nas RPCs: ambas recebem
-- `public.tipo_documento_enum` e o novo valor entra pela mesma porta.
-- ============================================================================

alter type public.tipo_documento_enum add value if not exists 'bi_verso';

comment on type public.tipo_documento_enum is
  'Documentos da inscrição. `bi` = frente do BI, `bi_verso` = parte de trás do BI.';
