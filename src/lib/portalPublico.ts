import { supabase } from './supabase'
import type { EstadoInscricao, TipoAvaliacao, TipoDocumento, Turno } from '../types/database'

/**
 * Consulta pública da inscrição (migração 039).
 *
 * O candidato identifica-se com o número de inscrição (ou o número de
 * estudante, já depois da matrícula) mais o BI que indicou ou o telemóvel com
 * que se inscreveu. O servidor devolve só o que é dele: estado, documentos e
 * as notas que o formador já publicou (pauta fechada).
 */

export type MotivoFalha = 'dados' | 'nao_encontrado' | 'bloqueado'

export class ErroPortal extends Error {}

export interface DocumentoPortal {
  tipo: TipoDocumento
  validado: boolean
  temFicheiro: boolean
  /** Recibo escrito pelo próprio candidato na inscrição. */
  texto: string | null
  criadoEm: string | null
}

export interface NotaPortal {
  item: string
  tipo: TipoAvaliacao
  peso: number
  notaMaxima: number
  /** null = pauta fechada sem nota lançada. */
  nota: number | null
  data: string | null
}

export interface ResumoPortal {
  media: number | null
  exame: number | null
  final: number | null
  aprovado: boolean
}

export interface TurmaPortal {
  nome: string
  turno: Turno
  ano: number | null
}

export interface InscricaoPortal {
  numero: string
  nome: string
  curso: string
  cursoCodigo: string
  turno: Turno
  estado: EstadoInscricao
  motivoRejeicao: string | null
  criadaEm: string | null
  turma: TurmaPortal | null
}

export interface AlunoPortal {
  numeroEstudante: string
  estado: string
  matriculadoEm: string | null
  turma: string | null
  turno: Turno | null
}

export interface NotasPortal {
  total: number
  /** Itens cuja pauta ainda não foi fechada pelo formador. */
  pendentes: number
  liberadas: NotaPortal[]
  resumo: ResumoPortal | null
}

export interface PortalOk {
  ok: true
  inscricao: InscricaoPortal
  documentos: DocumentoPortal[]
  aluno: AlunoPortal | null
  notas: NotasPortal | null
}

export interface PortalFalha {
  ok: false
  motivo: MotivoFalha
}

export type PortalResultado = PortalOk | PortalFalha

const TURNOS: Turno[] = ['manha', 'tarde', 'pos_laboral']
const ESTADOS: EstadoInscricao[] = ['pendente', 'em_analise', 'aprovado', 'rejeitado', 'com_pendencia']
const TIPOS_DOC: TipoDocumento[] = ['bi', 'foto_passe', 'certificado', 'comprovativo_pagamento']
const TIPOS_AV: TipoAvaliacao[] = ['avaliacao', 'exame', 'recurso']

/** Documentos que devem existir numa inscrição feita pelo site. */
export const DOCUMENTOS_ESPERADOS: { tipo: TipoDocumento; obrigatorio: boolean }[] = [
  { tipo: 'bi', obrigatorio: true },
  { tipo: 'comprovativo_pagamento', obrigatorio: false },
]

function obj(valor: unknown): Record<string, unknown> | null {
  return valor && typeof valor === 'object' && !Array.isArray(valor) ? (valor as Record<string, unknown>) : null
}

function texto(valor: unknown): string | null {
  return typeof valor === 'string' && valor.trim() ? valor : null
}

function num(valor: unknown): number | null {
  if (valor === null || valor === undefined || valor === '') return null
  const n = typeof valor === 'number' ? valor : Number(valor)
  return Number.isFinite(n) ? n : null
}

function turno(valor: unknown): Turno {
  return typeof valor === 'string' && (TURNOS as string[]).includes(valor) ? (valor as Turno) : 'manha'
}

function turnoOuNull(valor: unknown): Turno | null {
  return typeof valor === 'string' && (TURNOS as string[]).includes(valor) ? (valor as Turno) : null
}

function estado(valor: unknown): EstadoInscricao {
  return typeof valor === 'string' && (ESTADOS as string[]).includes(valor)
    ? (valor as EstadoInscricao)
    : 'pendente'
}

function tipoDoc(valor: unknown): TipoDocumento | null {
  return typeof valor === 'string' && (TIPOS_DOC as string[]).includes(valor)
    ? (valor as TipoDocumento)
    : null
}

function tipoAvaliacao(valor: unknown): TipoAvaliacao {
  return typeof valor === 'string' && (TIPOS_AV as string[]).includes(valor)
    ? (valor as TipoAvaliacao)
    : 'avaliacao'
}

function normalizarDocumentos(bruto: unknown): DocumentoPortal[] {
  if (!Array.isArray(bruto)) return []
  return bruto.flatMap((item) => {
    const d = obj(item)
    const tipo = tipoDoc(d?.tipo)
    if (!d || !tipo) return []
    return [
      {
        tipo,
        validado: d.validado === true,
        temFicheiro: d.tem_ficheiro === true,
        texto: texto(d.texto),
        criadoEm: texto(d.criado_em),
      } satisfies DocumentoPortal,
    ]
  })
}

function normalizarNotas(bruto: unknown): NotasPortal | null {
  const n = obj(bruto)
  if (!n) return null

  const liberadas: NotaPortal[] = (Array.isArray(n.liberadas) ? n.liberadas : []).flatMap((item) => {
    const i = obj(item)
    if (!i || typeof i.item !== 'string') return []
    return [
      {
        item: i.item,
        tipo: tipoAvaliacao(i.tipo),
        peso: num(i.peso) ?? 1,
        notaMaxima: num(i.nota_maxima) ?? 20,
        nota: num(i.nota),
        data: texto(i.data),
      } satisfies NotaPortal,
    ]
  })

  const r = obj(n.resumo)

  return {
    total: num(n.total) ?? 0,
    pendentes: num(n.pendentes) ?? 0,
    liberadas,
    resumo: r
      ? {
          media: num(r.media),
          exame: num(r.exame),
          final: num(r.final),
          aprovado: r.aprovado === true,
        }
      : null,
  }
}

function mensagemDoErro(erro: { message?: string } | null): string {
  const m = erro?.message?.trim() ?? ''
  if (/failed to fetch|networkerror|load failed|fetch failed/i.test(m)) {
    return 'Sem ligação à internet. Verifique a ligação e tente outra vez.'
  }
  return 'Não foi possível consultar agora. Tente outra vez dentro de momentos.'
}

export async function consultarPortal(numero: string, identificador: string): Promise<PortalResultado> {
  const { data, error } = await supabase.rpc('portal_publico', {
    p_numero: numero.trim(),
    p_identificador: identificador.trim(),
  })

  if (error) throw new ErroPortal(mensagemDoErro(error))

  const bruto = obj(data)
  if (!bruto || bruto.ok !== true) {
    const motivo = bruto?.motivo
    return {
      ok: false,
      motivo: motivo === 'bloqueado' || motivo === 'dados' ? motivo : 'nao_encontrado',
    }
  }

  const inscricao = obj(bruto.inscricao)
  if (!inscricao || typeof inscricao.numero !== 'string') {
    throw new ErroPortal('Resposta inesperada do servidor. Tente outra vez.')
  }

  const turma = obj(inscricao.turma)
  const aluno = obj(bruto.aluno)

  return {
    ok: true,
    inscricao: {
      numero: inscricao.numero,
      nome: texto(inscricao.nome) ?? '',
      curso: texto(inscricao.curso) ?? '',
      cursoCodigo: texto(inscricao.curso_codigo) ?? '',
      turno: turno(inscricao.turno),
      estado: estado(inscricao.estado),
      motivoRejeicao: texto(inscricao.motivo_rejeicao),
      criadaEm: texto(inscricao.criada_em),
      turma: turma
        ? {
            nome: texto(turma.nome) ?? '',
            turno: turno(turma.turno),
            ano: num(turma.ano),
          }
        : null,
    },
    documentos: normalizarDocumentos(bruto.documentos),
    aluno: aluno
      ? {
          numeroEstudante: texto(aluno.numero_estudante) ?? '',
          estado: texto(aluno.estado) ?? 'ativo',
          matriculadoEm: texto(aluno.matriculado_em),
          turma: texto(aluno.turma),
          turno: turnoOuNull(aluno.turno),
        }
      : null,
    notas: normalizarNotas(bruto.notas),
  }
}
