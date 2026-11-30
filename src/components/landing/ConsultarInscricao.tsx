import { useEffect, useId, useState } from 'react'
import {
  DOCUMENTOS_ESPERADOS,
  ErroPortal,
  PASSWORD_MIN,
  REFERENCIA_MIN,
  consultarPortal,
  normalizarReferencia,
  recuperarPassword,
  type InscricaoPortal,
  type MotivoFalha,
  type PortalOk,
} from '../../lib/portalPublico'
import {
  ESTADO_LABELS,
  TIPO_AVALIACAO_LABELS,
  TIPO_DOC_LABELS,
  TURNO_LABELS,
  notaLabel,
  type TipoDocumento,
} from '../../types/database'

interface Props {
  /** Referência vinda do recibo de inscrição ("Consultar a minha inscrição"). */
  referenciaInicial?: string | null
}

/** '2026-11-28T10:00:00Z' → '28/11/2026' */
function dataCurta(valor: string | null): string | null {
  if (!valor) return null
  const d = new Date(valor)
  if (Number.isNaN(d.getTime())) return null
  return d.toLocaleDateString('pt-PT', { day: '2-digit', month: '2-digit', year: 'numeric' })
}

function estadoDocumento(inscricao: InscricaoPortal, tipo: TipoDocumento): { rotulo: string; tom: 'ok' | 'espera' | 'falta' } {
  const docs = inscricao.documentos.filter((d) => d.tipo === tipo)
  if (docs.some((d) => d.validado)) return { rotulo: 'Validado', tom: 'ok' }
  if (docs.length > 0) return { rotulo: 'Recebido, à espera de validação', tom: 'espera' }
  return { rotulo: 'Em falta', tom: 'falta' }
}

/** Uma ficha por curso: estado, documentos e notas. */
function FichaInscricao({ inscricao }: { inscricao: InscricaoPortal }) {
  const docsExtra = inscricao.documentos.filter((d) => !DOCUMENTOS_ESPERADOS.some((e) => e.tipo === d.tipo))
  const meta = [
    TURNO_LABELS[inscricao.turno],
    inscricao.turma ? `${inscricao.turma.nome}${inscricao.turma.ano ? ` · ${inscricao.turma.ano}` : ''}` : null,
    dataCurta(inscricao.criadaEm),
  ]
    .filter(Boolean)
    .join(' · ')

  return (
    <article className="lp-ficha">
      <div className="lp-ficha-topo">
        <div>
          <p className="lp-ficha-curso">{inscricao.curso}</p>
          {meta && <p className="lp-ficha-meta">{meta}</p>}
        </div>
        <span className={`lp-estado lp-estado--${inscricao.estado}`}>{ESTADO_LABELS[inscricao.estado]}</span>
      </div>

      {inscricao.estado === 'rejeitado' && inscricao.motivoRejeicao && (
        <p className="lp-ficha-nota">Motivo indicado pela secretaria: {inscricao.motivoRejeicao}</p>
      )}

      <dl className="lp-ficha-linhas">
        <div>
          <dt>Turno</dt>
          <dd>{TURNO_LABELS[inscricao.turno]}</dd>
        </div>
        <div>
          <dt>Turma</dt>
          <dd>
            {inscricao.turma
              ? `${inscricao.turma.nome}${inscricao.turma.ano ? ` · ${inscricao.turma.ano}` : ''}`
              : 'A secretaria atribui na matrícula'}
          </dd>
        </div>
        {inscricao.aluno && (
          <div>
            <dt>Nº de estudante</dt>
            <dd>{inscricao.aluno.numeroEstudante}</dd>
          </div>
        )}
      </dl>

      <h3 className="lp-ficha-secao">Documentos</h3>
      <ul className="lp-docs">
        {DOCUMENTOS_ESPERADOS.map(({ tipo, obrigatorio }) => {
          const est = estadoDocumento(inscricao, tipo)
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

      {!inscricao.aluno && (
        <p className="lp-texto lp-ficha-nota">
          As notas ficam disponíveis depois de a inscrição ser aprovada e a matrícula feita na secretaria.
        </p>
      )}

      {inscricao.aluno && inscricao.notas && inscricao.notas.total === 0 && (
        <p className="lp-texto lp-ficha-nota">
          Este curso ainda não tem avaliações definidas. A secretaria avisa quando houver notas.
        </p>
      )}

      {inscricao.aluno && inscricao.notas && inscricao.notas.total > 0 && (
        <>
          {inscricao.notas.liberadas.length === 0 ? (
            <p className="lp-texto lp-ficha-nota">
              Ainda não há notas publicadas. Elas aparecem aqui quando o formador fechar a pauta de cada avaliação.
            </p>
          ) : (
            <table className="lp-notas">
              <caption className="lp-notas-legenda">
                {inscricao.notas.liberadas.length} de {inscricao.notas.total} avaliações publicadas
              </caption>
              <thead>
                <tr>
                  <th scope="col">Avaliação</th>
                  <th scope="col">Data</th>
                  <th scope="col">Nota</th>
                </tr>
              </thead>
              <tbody>
                {inscricao.notas.liberadas.map((n) => (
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

          {inscricao.notas.pendentes > 0 && (
            <p className="lp-ficha-nota">
              {inscricao.notas.pendentes === 1
                ? 'Falta publicar 1 avaliação.'
                : `Faltam publicar ${inscricao.notas.pendentes} avaliações.`}{' '}
              A nota final aparece quando estiverem todas lançadas.
            </p>
          )}

          {inscricao.notas.resumo && (
            <div className="lp-boletim">
              <div>
                <span>Média das avaliações</span>
                <b>{notaLabel(inscricao.notas.resumo.media)}</b>
              </div>
              <div>
                <span>Exame</span>
                <b>{notaLabel(inscricao.notas.resumo.exame)}</b>
              </div>
              <div className="lp-boletim-final">
                <span>Nota final</span>
                <b>{notaLabel(inscricao.notas.resumo.final)}</b>
              </div>
              <p className={`lp-boletim-estado ${inscricao.notas.resumo.aprovado ? 'is-ok' : 'is-reprovado'}`}>
                {inscricao.notas.resumo.aprovado ? 'Aprovado' : 'Não aprovado'}
              </p>
            </div>
          )}
        </>
      )}
    </article>
  )
}

/**
 * Portal do aluno: referência + palavra-passe, todas as inscrições da conta.
 *
 * As notas só aparecem depois de o formador fechar a pauta no sistema central —
 * a regra é do servidor, não desta página.
 */
export default function ConsultarInscricao({ referenciaInicial = null }: Props) {
  const base = useId()
  const [modo, setModo] = useState<'entrar' | 'recuperar'>('entrar')
  const [referencia, setReferencia] = useState('')
  const [password, setPassword] = useState('')
  const [resultado, setResultado] = useState<PortalOk | null>(null)
  const [falha, setFalha] = useState<MotivoFalha | null>(null)
  const [erro, setErro] = useState<string | null>(null)
  const [carregando, setCarregando] = useState(false)

  // Recuperação
  const [telefone, setTelefone] = useState('')
  const [nova, setNova] = useState('')
  const [repetida, setRepetida] = useState('')
  const [aviso, setAviso] = useState<string | null>(null)
  const [recuperada, setRecuperada] = useState(false)

  // O recibo da inscrição acabada de enviar traz a referência já preenchida.
  useEffect(() => {
    if (referenciaInicial) setReferencia(normalizarReferencia(referenciaInicial))
  }, [referenciaInicial])

  const limparResultado = () => {
    setResultado(null)
    setFalha(null)
    setErro(null)
  }

  const consultar = async (e: React.FormEvent) => {
    e.preventDefault()
    if (carregando) return
    setErro(null)
    setAviso(null)

    if (referencia.length < REFERENCIA_MIN || password.length === 0) {
      setFalha('dados')
      setResultado(null)
      return
    }

    setCarregando(true)
    try {
      const r = await consultarPortal(referencia, password)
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

  const recuperar = async (e: React.FormEvent) => {
    e.preventDefault()
    if (carregando) return
    setErro(null)
    setAviso(null)

    if (referencia.length < REFERENCIA_MIN || !telefone.trim() || nova.length < PASSWORD_MIN) {
      setAviso('Preencha a referência, o telemóvel e uma palavra-passe com pelo menos 6 caracteres.')
      return
    }
    if (nova !== repetida) {
      setAviso('As duas palavras-passe não são iguais.')
      return
    }

    setCarregando(true)
    try {
      const r = await recuperarPassword(referencia, telefone, nova)
      if (r.ok) {
        setModo('entrar')
        setRecuperada(true)
        setPassword('')
        setNova('')
        setRepetida('')
        setTelefone('')
        setAviso('Palavra-passe alterada. Entre com a nova palavra-passe.')
      } else {
        setRecuperada(false)
        setAviso(
          r.motivo === 'bloqueado'
            ? 'Demasiadas tentativas com esta referência. Aguarde 15 minutos ou fale com a secretaria.'
            : 'Não encontrámos essa referência com esse telemóvel. Confirme os dois e tente outra vez.',
        )
      }
    } catch (err) {
      setRecuperada(false)
      setAviso(err instanceof ErroPortal ? err.message : 'Não foi possível agora. Tente outra vez.')
    } finally {
      setCarregando(false)
    }
  }

  return (
    <div className="lp-portal">
      {modo === 'entrar' ? (
        <form className="lp-portal-form" onSubmit={consultar} noValidate aria-describedby={`${base}-ajuda`}>
          <div className="lp-campo">
            <label htmlFor={`${base}-referencia`}>
              Referência <span className="lp-obrigatorio">*</span>
            </label>
            <input
              id={`${base}-referencia`}
              className="lp-input lp-mono"
              value={referencia}
              onChange={(e) => {
                setReferencia(normalizarReferencia(e.target.value).slice(0, 12))
                limparResultado()
                setAviso(null)
              }}
              placeholder="20260001"
              inputMode="numeric"
              autoComplete="username"
              spellCheck={false}
            />
          </div>

          <div className="lp-campo">
            <label htmlFor={`${base}-password`}>
              Palavra-passe <span className="lp-obrigatorio">*</span>
            </label>
            <input
              id={`${base}-password`}
              className="lp-input"
              type="password"
              value={password}
              onChange={(e) => {
                setPassword(e.target.value)
                limparResultado()
              }}
              autoComplete="current-password"
            />
          </div>

          <p className="lp-ajuda" id={`${base}-ajuda`}>
            A referência que recebeu no fim da inscrição (ano + número) e a palavra-passe que definiu. A mesma
            referência serve para todos os cursos.
          </p>

          <button type="submit" className="lp-btn lp-btn--larga" disabled={carregando}>
            {carregando ? 'A consultar…' : 'Consultar'}
          </button>

          <button
            type="button"
            className="lp-portal-ligacao"
            onClick={() => {
              setModo('recuperar')
              setFalha(null)
              setErro(null)
              setRecuperada(false)
              setAviso(null)
            }}
          >
            Esqueceu a palavra-passe?
          </button>
        </form>
      ) : (
        <form className="lp-portal-form" onSubmit={recuperar} noValidate aria-describedby={`${base}-rec-ajuda`}>
          <p className="lp-portal-form-titulo">Recuperar a palavra-passe</p>

          <div className="lp-campo">
            <label htmlFor={`${base}-rec-referencia`}>
              Referência <span className="lp-obrigatorio">*</span>
            </label>
            <input
              id={`${base}-rec-referencia`}
              className="lp-input lp-mono"
              value={referencia}
              onChange={(e) => setReferencia(normalizarReferencia(e.target.value).slice(0, 12))}
              placeholder="20260001"
              inputMode="numeric"
              autoComplete="username"
              spellCheck={false}
            />
          </div>

          <div className="lp-campo">
            <label htmlFor={`${base}-rec-telefone`}>
              Telemóvel da inscrição <span className="lp-obrigatorio">*</span>
            </label>
            <input
              id={`${base}-rec-telefone`}
              className="lp-input"
              value={telefone}
              onChange={(e) => setTelefone(e.target.value)}
              inputMode="tel"
              autoComplete="tel"
              placeholder="+258 84 000 0000"
            />
          </div>

          <div className="lp-campo">
            <label htmlFor={`${base}-rec-nova`}>
              Nova palavra-passe <span className="lp-obrigatorio">*</span>
            </label>
            <input
              id={`${base}-rec-nova`}
              className="lp-input"
              type="password"
              value={nova}
              onChange={(e) => setNova(e.target.value)}
              autoComplete="new-password"
            />
          </div>

          <div className="lp-campo">
            <label htmlFor={`${base}-rec-repetida`}>
              Repetir palavra-passe <span className="lp-obrigatorio">*</span>
            </label>
            <input
              id={`${base}-rec-repetida`}
              className="lp-input"
              type="password"
              value={repetida}
              onChange={(e) => setRepetida(e.target.value)}
              autoComplete="new-password"
            />
          </div>

          <p className="lp-ajuda" id={`${base}-rec-ajuda`}>
            Mínimo 6 caracteres. Confirme com o telemóvel que indicou na inscrição.
          </p>

          <button type="submit" className="lp-btn lp-btn--larga" disabled={carregando}>
            {carregando ? 'A guardar…' : 'Definir nova palavra-passe'}
          </button>

          <button
            type="button"
            className="lp-portal-ligacao"
            onClick={() => {
              setModo('entrar')
              setAviso(null)
            }}
          >
            Voltar ao início de sessão
          </button>
        </form>
      )}

      <div className="lp-portal-resultado" aria-live="polite">
        {!resultado && !falha && !erro && (
          <div className="lp-portal-vazio">
            <p className="lp-portal-vazio-titulo">Acompanhe a sua inscrição.</p>
            <p className="lp-texto">
              Veja o estado, os documentos que faltam e as notas de cada avaliação. Uma referência só, para todos
              os cursos que fizer.
            </p>
          </div>
        )}

        {aviso && (
          <p className={recuperada ? 'lp-portal-sucesso' : 'lp-erro'}>
            <span aria-hidden>{recuperada ? '✓' : '!'}</span>
            <span>{aviso}</span>
          </p>
        )}

        {falha === 'dados' && (
          <p className="lp-erro">
            <span aria-hidden>!</span>
            <span>Preencha a referência e a palavra-passe.</span>
          </p>
        )}

        {falha === 'nao_encontrado' && (
          <p className="lp-erro">
            <span aria-hidden>!</span>
            <span>
              Referência ou palavra-passe errada. Confirme a referência (oito dígitos, começa pelo ano) ou use
              “Esqueceu a palavra-passe?”.
            </span>
          </p>
        )}

        {falha === 'bloqueado' && (
          <p className="lp-erro">
            <span aria-hidden>!</span>
            <span>Demasiadas tentativas com esta referência. Aguarde 15 minutos ou fale com a secretaria.</span>
          </p>
        )}

        {erro && (
          <p className="lp-erro">
            <span aria-hidden>!</span>
            <span>{erro}</span>
          </p>
        )}

        {resultado && (
          <>
            <div className="lp-portal-identidade">
              <div>
                <p className="lp-ficha-numero">Referência {resultado.aluno.referencia}</p>
                <p className="lp-ficha-nome">{resultado.aluno.nome}</p>
              </div>
              <span className="lp-portal-contagem">
                {resultado.inscricoes.length === 1
                  ? '1 inscrição'
                  : `${resultado.inscricoes.length} inscrições`}
              </span>
            </div>

            {resultado.inscricoes.length === 0 && (
              <p className="lp-portal-vazio lp-texto">
                Esta conta ainda não tem inscrições. Se acabou de se inscrever, fale com a secretaria.
              </p>
            )}

            {resultado.inscricoes.map((inscricao) => (
              <FichaInscricao key={inscricao.numero} inscricao={inscricao} />
            ))}
          </>
        )}
      </div>
    </div>
  )
}
