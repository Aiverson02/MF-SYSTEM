import { useEffect, useId, useState } from 'react'
import { DOCUMENTOS_ESPERADOS, ErroPortal, consultarPortal, type PortalOk } from '../../lib/portalPublico'
import {
  ESTADO_LABELS,
  TIPO_AVALIACAO_LABELS,
  TIPO_DOC_LABELS,
  TURNO_LABELS,
  notaLabel,
  type TipoDocumento,
} from '../../types/database'

interface Props {
  /** Número vindo do recibo de inscrição ("Consultar esta inscrição"). */
  numeroInicial?: string | null
}

/** '2026-11-28T10:00:00Z' → '28/11/2026' */
function dataCurta(valor: string | null): string | null {
  if (!valor) return null
  const d = new Date(valor)
  if (Number.isNaN(d.getTime())) return null
  return d.toLocaleDateString('pt-PT', { day: '2-digit', month: '2-digit', year: 'numeric' })
}

function estadoDocumento(r: PortalOk, tipo: TipoDocumento): { rotulo: string; tom: 'ok' | 'espera' | 'falta' } {
  const docs = r.documentos.filter((d) => d.tipo === tipo)
  if (docs.some((d) => d.validado)) return { rotulo: 'Validado', tom: 'ok' }
  if (docs.length > 0) return { rotulo: 'Recebido, à espera de validação', tom: 'espera' }
  return { rotulo: 'Em falta', tom: 'falta' }
}

/**
 * Portal do candidato/aluno: estado da inscrição, documentos e notas.
 *
 * Sem sessão nem password: o segundo factor é o BI ou o telemóvel que consta
 * na inscrição. As notas só aparecem depois de o formador fechar a pauta no
 * sistema central — a regra é do servidor, não desta página.
 */
export default function ConsultarInscricao({ numeroInicial = null }: Props) {
  const base = useId()
  const [numero, setNumero] = useState('')
  const [identificador, setIdentificador] = useState('')
  const [resultado, setResultado] = useState<PortalOk | null>(null)
  const [falha, setFalha] = useState<'nao_encontrado' | 'bloqueado' | 'dados' | null>(null)
  const [erro, setErro] = useState<string | null>(null)
  const [carregando, setCarregando] = useState(false)

  // O recibo da inscrição acabada de enviar traz o número já preenchido.
  useEffect(() => {
    if (numeroInicial) setNumero(numeroInicial)
  }, [numeroInicial])

  const limparResultado = () => {
    setResultado(null)
    setFalha(null)
    setErro(null)
  }

  const consultar = async (e: React.FormEvent) => {
    e.preventDefault()
    if (carregando) return
    setErro(null)

    if (!numero.trim() || !identificador.trim()) {
      setFalha('dados')
      setResultado(null)
      return
    }

    setCarregando(true)
    try {
      const r = await consultarPortal(numero, identificador)
      if (r.ok) {
        setResultado(r)
        setFalha(null)
      } else {
        setResultado(null)
        setFalha(r.motivo)
      }
    } catch (err) {
      setResultado(null)
      setFalha(null)
      setErro(err instanceof ErroPortal ? err.message : 'Não foi possível consultar agora. Tente outra vez.')
    } finally {
      setCarregando(false)
    }
  }

  const docsExtra = resultado
    ? resultado.documentos.filter((d) => !DOCUMENTOS_ESPERADOS.some((e) => e.tipo === d.tipo))
    : []

  return (
    <div className="lp-portal">
      <form className="lp-portal-form" onSubmit={consultar} noValidate aria-describedby={`${base}-ajuda`}>
        <div className="lp-campo">
          <label htmlFor={`${base}-numero`}>
            Nº de inscrição ou de estudante <span className="lp-obrigatorio">*</span>
          </label>
          <input
            id={`${base}-numero`}
            className="lp-input lp-mono"
            value={numero}
            onChange={(e) => {
              setNumero(e.target.value.toUpperCase())
              limparResultado()
            }}
            placeholder="INS-2026-000123"
            autoComplete="off"
            autoCapitalize="characters"
            spellCheck={false}
          />
        </div>

        <div className="lp-campo">
          <label htmlFor={`${base}-ident`}>
            BI ou WhatsApp da inscrição <span className="lp-obrigatorio">*</span>
          </label>
          <input
            id={`${base}-ident`}
            className="lp-input"
            value={identificador}
            onChange={(e) => {
              setIdentificador(e.target.value)
              limparResultado()
            }}
            placeholder="Nº do BI ou +258 84 000 0000"
            autoComplete="off"
            spellCheck={false}
          />
        </div>

        <p className="lp-ajuda" id={`${base}-ajuda`}>
          O BI que indicou ao inscrever-se ou o mesmo número de telemóvel. As notas aparecem aqui depois de o
          formador as publicar.
        </p>

        <button type="submit" className="lp-btn lp-btn--larga" disabled={carregando}>
          {carregando ? 'A consultar…' : 'Consultar'}
        </button>
      </form>

      <div className="lp-portal-resultado" aria-live="polite">
        {!resultado && !falha && !erro && (
          <div className="lp-portal-vazio">
            <p className="lp-portal-vazio-titulo">Acompanhe a sua inscrição.</p>
            <p className="lp-texto">
              Veja o estado, os documentos que faltam e as notas de cada avaliação. Guarde o número que recebeu
              no fim da inscrição — cada curso tem o seu.
            </p>
          </div>
        )}

        {falha === 'dados' && (
          <p className="lp-erro">
            <span aria-hidden>!</span>
            <span>Preencha o número e o BI ou telemóvel da inscrição.</span>
          </p>
        )}

        {falha === 'nao_encontrado' && (
          <p className="lp-erro">
            <span aria-hidden>!</span>
            <span>
              Não encontrámos nenhuma inscrição com esse número e esse BI/telemóvel. Confirme o número (começa
              por INS-) ou fale com a secretaria.
            </span>
          </p>
        )}

        {falha === 'bloqueado' && (
          <p className="lp-erro">
            <span aria-hidden>!</span>
            <span>
              Demasiadas tentativas com este número. Aguarde 15 minutos ou fale com a secretaria.
            </span>
          </p>
        )}

        {erro && (
          <p className="lp-erro">
            <span aria-hidden>!</span>
            <span>{erro}</span>
          </p>
        )}

        {resultado && (
          <div className="lp-ficha">
            <div className="lp-ficha-topo">
              <div>
                <p className="lp-ficha-numero">{resultado.inscricao.numero}</p>
                <p className="lp-ficha-nome">{resultado.inscricao.nome}</p>
              </div>
              <span className={`lp-estado lp-estado--${resultado.inscricao.estado}`}>
                {ESTADO_LABELS[resultado.inscricao.estado]}
              </span>
            </div>

            {resultado.inscricao.estado === 'rejeitado' && resultado.inscricao.motivoRejeicao && (
              <p className="lp-ficha-nota">Motivo indicado pela secretaria: {resultado.inscricao.motivoRejeicao}</p>
            )}

            <dl className="lp-ficha-linhas">
              <div>
                <dt>Curso</dt>
                <dd>{resultado.inscricao.curso}</dd>
              </div>
              <div>
                <dt>Turno</dt>
                <dd>{TURNO_LABELS[resultado.inscricao.turno]}</dd>
              </div>
              <div>
                <dt>Turma</dt>
                <dd>
                  {resultado.inscricao.turma
                    ? `${resultado.inscricao.turma.nome}${resultado.inscricao.turma.ano ? ` · ${resultado.inscricao.turma.ano}` : ''}`
                    : 'A secretaria atribui na matrícula'}
                </dd>
              </div>
              {resultado.aluno && (
                <div>
                  <dt>Nº de estudante</dt>
                  <dd>{resultado.aluno.numeroEstudante}</dd>
                </div>
              )}
              {dataCurta(resultado.inscricao.criadaEm) && (
                <div>
                  <dt>Inscrição</dt>
                  <dd>{dataCurta(resultado.inscricao.criadaEm)}</dd>
                </div>
              )}
            </dl>

            <h3 className="lp-ficha-secao">Documentos</h3>
            <ul className="lp-docs">
              {DOCUMENTOS_ESPERADOS.map(({ tipo, obrigatorio }) => {
                const est = estadoDocumento(resultado, tipo)
                return (
                  <li key={tipo} className={`lp-doc lp-doc--${est.tom}`}>
                    <span className="lp-doc-nome">
                      {TIPO_DOC_LABELS[tipo]}
                      {obrigatorio ? '' : ' (se já pagou)'}
                    </span>
                    <span className="lp-doc-estado">{est.rotulo}</span>
                  </li>
                )
              })}
              {docsExtra.map((d) => (
                <li key={d.tipo} className={`lp-doc lp-doc--${d.validado ? 'ok' : 'espera'}`}>
                  <span className="lp-doc-nome">{TIPO_DOC_LABELS[d.tipo]}</span>
                  <span className="lp-doc-estado">{d.validado ? 'Validado' : 'Recebido, à espera de validação'}</span>
                </li>
              ))}
            </ul>

            <h3 className="lp-ficha-secao">Notas</h3>

            {!resultado.aluno && (
              <p className="lp-texto lp-ficha-nota">
                As notas ficam disponíveis depois de a inscrição ser aprovada e a matrícula feita na secretaria.
              </p>
            )}

            {resultado.aluno && resultado.notas && resultado.notas.total === 0 && (
              <p className="lp-texto lp-ficha-nota">
                Este curso ainda não tem avaliações definidas. A secretaria avisa quando houver notas.
              </p>
            )}

            {resultado.aluno && resultado.notas && resultado.notas.total > 0 && (
              <>
                {resultado.notas.liberadas.length === 0 ? (
                  <p className="lp-texto lp-ficha-nota">
                    Ainda não há notas publicadas. Elas aparecem aqui quando o formador fechar a pauta de cada
                    avaliação.
                  </p>
                ) : (
                  <table className="lp-notas">
                    <caption className="lp-notas-legenda">
                      {resultado.notas.liberadas.length} de {resultado.notas.total} avaliações publicadas
                    </caption>
                    <thead>
                      <tr>
                        <th scope="col">Avaliação</th>
                        <th scope="col">Data</th>
                        <th scope="col">Nota</th>
                      </tr>
                    </thead>
                    <tbody>
                      {resultado.notas.liberadas.map((n) => (
                        <tr key={n.item}>
                          <th scope="row">
                            {n.item}
                            <span className="lp-notas-tipo">{TIPO_AVALIACAO_LABELS[n.tipo]}</span>
                          </th>
                          <td>{dataCurta(n.data) ?? '—'}</td>
                          <td className="lp-notas-valor">
                            {notaLabel(n.nota)}
                            <span>/{n.notaMaxima}</span>
                          </td>
                        </tr>
                      ))}
                    </tbody>
                  </table>
                )}

                {resultado.notas.pendentes > 0 && (
                  <p className="lp-ficha-nota">
                    {resultado.notas.pendentes === 1
                      ? 'Falta publicar 1 avaliação.'
                      : `Faltam publicar ${resultado.notas.pendentes} avaliações.`}{' '}
                    A nota final aparece quando estiverem todas lançadas.
                  </p>
                )}

                {resultado.notas.resumo && (
                  <div className="lp-boletim">
                    <div>
                      <span>Média das avaliações</span>
                      <b>{notaLabel(resultado.notas.resumo.media)}</b>
                    </div>
                    <div>
                      <span>Exame</span>
                      <b>{notaLabel(resultado.notas.resumo.exame)}</b>
                    </div>
                    <div className="lp-boletim-final">
                      <span>Nota final</span>
                      <b>{notaLabel(resultado.notas.resumo.final)}</b>
                    </div>
                    <p className={`lp-boletim-estado ${resultado.notas.resumo.aprovado ? 'is-ok' : 'is-reprovado'}`}>
                      {resultado.notas.resumo.aprovado ? 'Aprovado' : 'Não aprovado'}
                    </p>
                  </div>
                )}
              </>
            )}
          </div>
        )}
      </div>
    </div>
  )
}
