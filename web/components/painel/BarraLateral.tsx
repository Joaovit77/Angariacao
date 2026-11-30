"use client";

/* ================================================================
   SIDEBAR
   Port das linhas 193–245 do index.html + wireNav()/updateNavBadges()
   do app.js. Os itens continuam sendo <button> (o CSS .nav-item não
   reseta o sublinhado de <a>), mas agora navegam por URL — cada view
   virou uma rota (§4 do MIGRATION_NEXT.md).
   ================================================================ */
import { useEffect, useMemo } from "react";
import { usePathname, useRouter } from "next/navigation";
import MarcaApp from "@/components/MarcaApp";
import { rotuloUsuario, useSessao } from "@/components/SessaoProvider";
import { contarRespostasPendentes } from "@/lib/calculo/respostas";
import { STATUS_FLOW } from "@/lib/constantes";
import { todayISO } from "@/lib/datas";
import { useAppStore } from "@/lib/store";
import {
  type Badge,
  FERRAMENTAS_ANGARIACAO,
  ROTA_ANGARIACAO,
  rotaCorresponde,
} from "./ferramentasAngariacao";

const STATUS_FUNIL: readonly string[] = STATUS_FLOW;

const TOOLTIP_BADGES: Record<Badge, string> = {
  pipeline: "Imóveis ativos no funil (exclui Locado, Perdido, Cancelado e Retirados)",
  agenda: "Compromissos pendentes na agenda",
  respostas: "Conversas com respostas ainda não lidas",
  radar: "Novos anúncios encontrados no Radar",
};

interface ItemNav {
  rota: string;
  texto: string;
  icone: React.ReactNode;
  badge?: Badge;
  /** Outras rotas que acendem este item (um item que agrupa telas). */
  rotasAtivas?: string[];
}

const ITEM_CEREBRO_IA: ItemNav = {
  rota: "/cerebro-ia",
  texto: "Cérebro da IA",
  icone: (
    <svg className="ic" viewBox="0 0 24 24" fill="none" stroke="currentColor" strokeWidth="2">
      <path d="M9.5 4.5A3 3 0 0 0 4 6v2a3 3 0 0 0-1 5.5A3.5 3.5 0 0 0 6.5 19H10V5.5a2 2 0 0 0-.5-1Z" />
      <path d="M14.5 4.5A3 3 0 0 1 20 6v2a3 3 0 0 1 1 5.5 3.5 3.5 0 0 1-3.5 5.5H14V5.5a2 2 0 0 1 .5-1Z" />
      <path d="M7 9h3M14 9h3M6 14h4M14 14h4" />
    </svg>
  ),
};

const ITENS: ItemNav[] = [
  {
    rota: "/home",
    texto: "Início",
    icone: (
      <svg className="ic" viewBox="0 0 24 24" fill="none" stroke="currentColor" strokeWidth="2">
        <path d="M3 11l9-8 9 8" />
        <path d="M5 10v10a1 1 0 0 0 1 1h4v-6h4v6h4a1 1 0 0 0 1-1V10" />
      </svg>
    ),
  },
  {
    rota: "/dashboard",
    texto: "Dashboard",
    icone: (
      <svg className="ic" viewBox="0 0 24 24" fill="none" stroke="currentColor" strokeWidth="2">
        <rect x="3" y="3" width="7" height="9" rx="1" />
        <rect x="14" y="3" width="7" height="5" rx="1" />
        <rect x="14" y="12" width="7" height="9" rx="1" />
        <rect x="3" y="16" width="7" height="5" rx="1" />
      </svg>
    ),
  },
  {
    rota: "/pipeline",
    texto: "Pipeline",
    badge: "pipeline",
    icone: (
      <svg className="ic" viewBox="0 0 24 24" fill="none" stroke="currentColor" strokeWidth="2">
        <path d="M3 3h18v4H3zM3 10h12v4H3zM3 17h7v4H3z" />
      </svg>
    ),
  },
  {
    rota: "/proprietarios",
    texto: "Proprietários",
    icone: (
      <svg className="ic" viewBox="0 0 24 24" fill="none" stroke="currentColor" strokeWidth="2">
        <path d="M16 21v-2a4 4 0 0 0-4-4H6a4 4 0 0 0-4 4v2" />
        <circle cx="9" cy="7" r="4" />
        <path d="M22 21v-2a4 4 0 0 0-3-3.87" />
        <path d="M16 3.13a4 4 0 0 1 0 7.75" />
      </svg>
    ),
  },
  {
    // Uma entrada para a área toda: as ferramentas de captação vivem em
    // FERRAMENTAS_ANGARIACAO e são alternadas pela faixa no topo da página
    // (NavAngariacao). Sem badge: o contador do Radar é da Central e fica lá.
    rota: ROTA_ANGARIACAO,
    texto: "Angariação",
    rotasAtivas: FERRAMENTAS_ANGARIACAO.map((f) => f.rota),
    icone: (
      <svg className="ic" viewBox="0 0 24 24" fill="none" stroke="currentColor" strokeWidth="2">
        <path d="M4 20V9l8-5 8 5v11" />
        <path d="M8 20v-6h8v6M3 20h18" />
        <path d="m16.5 5.5 1-2 1 2 2 .9-2 .9-1 2-1-2-2-.9z" />
      </svg>
    ),
  },
  {
    rota: "/repasses",
    texto: "Repasses",
    icone: (
      <svg className="ic" viewBox="0 0 24 24" fill="none" stroke="currentColor" strokeWidth="2">
        <path d="M4 7h16M4 17h16M7 4l-3 3 3 3M17 14l3 3-3 3" />
      </svg>
    ),
  },
  {
    // Interessados e oportunidades ficam separados do funil de imóveis.
    rota: "/vendas",
    texto: "Vendas",
    icone: (
      <svg className="ic" viewBox="0 0 24 24" fill="none" stroke="currentColor" strokeWidth="2">
        <path d="M20.6 13.4 13.4 20.6a2 2 0 0 1-2.8 0L3 13V3h10l7.6 7.6a2 2 0 0 1 0 2.8z" />
        <circle cx="7.5" cy="7.5" r="1.5" />
      </svg>
    ),
  },
  {
    rota: "/respostas",
    texto: "Mensagens",
    badge: "respostas",
    icone: (
      <svg className="ic" viewBox="0 0 24 24" fill="none" stroke="currentColor" strokeWidth="2">
        <path d="M21 11.5a8.38 8.38 0 0 1-9 8.4 8.5 8.5 0 0 1-3.8-.9L3 20l1.9-4.1A8.38 8.38 0 0 1 4 11.5a8.5 8.5 0 0 1 8.5-8.5 8.38 8.38 0 0 1 8.5 8.5z" />
      </svg>
    ),
  },
  {
    rota: "/metas",
    texto: "Metas",
    icone: (
      <svg className="ic" viewBox="0 0 24 24" fill="none" stroke="currentColor" strokeWidth="2">
        <circle cx="12" cy="12" r="9" />
        <circle cx="12" cy="12" r="5" />
        <circle cx="12" cy="12" r="1" />
      </svg>
    ),
  },
  {
    rota: "/agenda",
    texto: "Agenda",
    badge: "agenda",
    icone: (
      <svg className="ic" viewBox="0 0 24 24" fill="none" stroke="currentColor" strokeWidth="2">
        <rect x="3" y="5" width="18" height="16" rx="2" />
        <path d="M16 3v4M8 3v4M3 10h18" />
      </svg>
    ),
  },
  {
    rota: "/insights",
    texto: "Insights",
    icone: (
      <svg className="ic" viewBox="0 0 24 24" fill="none" stroke="currentColor" strokeWidth="2">
        <path d="M9 18h6M10 22h4M12 2a6 6 0 0 0-4 10.5c.7.66 1 1.3 1 2.5h6c0-1.2.3-1.84 1-2.5A6 6 0 0 0 12 2z" />
      </svg>
    ),
  },
  {
    rota: "/mapa",
    texto: "Mapa",
    icone: (
      <svg className="ic" viewBox="0 0 24 24" fill="none" stroke="currentColor" strokeWidth="2">
        <path d="M1 6v16l7-4 8 4 7-4V2l-7 4-8-4z" />
        <path d="M8 2v16M16 6v16" />
      </svg>
    ),
  },
  {
    rota: "/relatorios",
    texto: "Relatórios",
    icone: (
      <svg className="ic" viewBox="0 0 24 24" fill="none" stroke="currentColor" strokeWidth="2">
        <path d="M14 2H6a2 2 0 0 0-2 2v16a2 2 0 0 0 2 2h12a2 2 0 0 0 2-2V8z" />
        <path d="M14 2v6h6M9 13h6M9 17h6M9 9h1" />
      </svg>
    ),
  },
  {
    rota: "/assistente",
    texto: "Assistente",
    icone: (
      <svg className="ic" viewBox="0 0 24 24" fill="none" stroke="currentColor" strokeWidth="2">
        <path d="M12 3l1.4 4.1L17.5 8.5l-4.1 1.4L12 14l-1.4-4.1L6.5 8.5l4.1-1.4z" />
        <path d="M18.5 14l.8 2.2 2.2.8-2.2.8-.8 2.2-.8-2.2-2.2-.8 2.2-.8z" />
        <path d="M6 15l.7 1.8 1.8.7-1.8.7L6 20l-.7-1.8-1.8-.7 1.8-.7z" />
      </svg>
    ),
  },
  {
    // Perto do fim de propósito: é tela de referência, aberta para escrever uma
    // vez e revisar de vez em quando, não trabalho do dia. Sem badge pelo mesmo
    // motivo — não há nada aqui que se acumule cobrando atenção.
    rota: "/protocolos",
    texto: "Protocolos",
    icone: (
      <svg className="ic" viewBox="0 0 24 24" fill="none" stroke="currentColor" strokeWidth="2">
        <path d="M4 19.5A2.5 2.5 0 0 1 6.5 17H20" />
        <path d="M6.5 2H20v20H6.5A2.5 2.5 0 0 1 4 19.5v-15A2.5 2.5 0 0 1 6.5 2z" />
        <path d="M9 7h7M9 11h7" />
      </svg>
    ),
  },
  ITEM_CEREBRO_IA,
];

/** Fora do array acima porque não é do corretor: só aparece para quem tem
    o cargo (`ehAdmin`, confirmado pelo servidor). Esconder é conveniência
    — quem souber o endereço chega na página, e lá toda consulta volta 403
    sem o cargo. */
const ITEM_ADMIN: ItemNav = {
  rota: "/admin",
  texto: "Administração",
  icone: (
    <svg className="ic" viewBox="0 0 24 24" fill="none" stroke="currentColor" strokeWidth="2">
      <path d="M12 2l8 4v6c0 5-3.4 8.7-8 10-4.6-1.3-8-5-8-10V6z" />
      <path d="M9 12l2 2 4-4" />
    </svg>
  ),
};

export default function BarraLateral({
  aberta,
  aoFechar,
  aoAlternar,
  menuAtivo,
}: {
  aberta: boolean;
  aoFechar: () => void;
  aoAlternar: () => void;
  menuAtivo: boolean;
}) {
  const router = useRouter();
  const pathname = usePathname();
  const { usuario } = useSessao();
  const imoveis = useAppStore((s) => s.imoveis);
  const agenda = useAppStore((s) => s.agenda);
  const ehAdmin = useAppStore((s) => s.ehAdmin);
  const operaCarteira = useAppStore((s) => s.operaCarteira);
  const radarNovos = useAppStore((s) => s.radarNovos);

  /* Três menus, não dois. Quem opera o sistema sem trabalhar carteira
     vê a Administração e a explicação comum do Cérebro da IA: as telas de corretor abririam numa
     parede de zeros — e pior que vazias, elas mentem, porque uma caixa
     de respostas em branco diz "nada chegou" quando o que houve é que
     a conta não tem número de WhatsApp e nunca vai receber nada.
     Continua sendo conveniência: as rotas do corretor não recusam
     ninguém (são a carteira dele, vazia), e quem chegar por URL cai no
     redirecionamento do shell. */
  const itens = useMemo(() => {
    if (!ehAdmin) return ITENS;
    return operaCarteira ? [...ITENS, ITEM_ADMIN] : [ITEM_CEREBRO_IA, ITEM_ADMIN];
  }, [ehAdmin, operaCarteira]);

  // Prefetch das rotas: os itens são <button> com router.push (não <Link>),
  // então o Next não faz o prefetch automático. Sem isto, cada clique só
  // começa a buscar o chunk/RSC da view depois do clique, atrasando a pintura
  // (INP alto). Aquece o cache no mount. (No dev o prefetch é no-op — a
  // lentidão ao navegar em localhost é a compilação sob demanda, não isto.)
  useEffect(() => {
    for (const item of itens) {
      router.prefetch(item.rota);
      for (const rota of item.rotasAtivas ?? []) if (rota !== item.rota) router.prefetch(rota);
    }
  }, [router, itens]);

  // A caixa varre as notas de todos os imóveis; ao contrário dos outros dois
  // badges (um filter simples), vale memoizar — a barra re-renderiza a cada
  // navegação.
  const respostasPendentes = useMemo(() => contarRespostasPendentes(imoveis, todayISO()), [imoveis]);

  // updateNavBadges(): pipeline = imóveis no funil ainda não locados;
  // agenda = compromissos pendentes; respostas = imóveis com mensagem do
  // proprietário ainda não tratada.
  const badges: Record<Badge, number> = {
    pipeline: imoveis.filter((i) => !i.retirado && !i.arquivado && STATUS_FUNIL.includes(i.status) && i.status !== "Locado").length,
    agenda: agenda.filter((a) => !a.done).length,
    respostas: respostasPendentes,
    radar: radarNovos,
  };

  function navegar(rota: string) {
    router.push(rota);
    aoFechar();
  }

  return (
    <aside className={`sidebar${aberta ? " open" : ""}`} id="sidebar">
      {/* Faixa de cabeçalho da barra: no desktop tem a mesma altura da topbar,
          e a sua borda inferior CONTINUA a borda dela — uma linha só
          atravessando o app. Dentro, o hambúrguer; o logo fica abaixo. */}
      <div className="sidebar-head">
        <button
          type="button"
          className={`menu-toggle sidebar-menu${menuAtivo ? " is-x" : ""}`}
          onClick={aoAlternar}
          aria-label="Alternar menu"
          aria-expanded={menuAtivo}
        >
          <span className="ham" aria-hidden="true">
            <span></span>
            <span></span>
            <span></span>
          </span>
        </button>
      </div>

      <div className="brand">
        <MarcaApp className="brand-mark" alt="Angario" />
        <div className="brand-text">
          <span className="brand-title">Angario</span>
          <span className="brand-sub">CRM imobiliário</span>
        </div>
      </div>

      <div className="nav-group">
        {itens.map((item) => (
          <button
            key={item.rota}
            type="button"
            className={`nav-item${[item.rota, ...(item.rotasAtivas ?? [])].some((rota) => rotaCorresponde(pathname, rota)) ? " active" : ""}`}
            onClick={() => navegar(item.rota)}
            data-tip={item.texto}
          >
            {item.icone}
            {/* Rótulo em span: some quando a barra recolhe (vira só ícones);
                o data-tip vira tooltip no hover nesse estado. */}
            <span className="nav-item-txt">{item.texto}</span>
            {item.badge && (
              <span className="nav-item-badge" title={TOOLTIP_BADGES[item.badge]}>
                {badges[item.badge]}
              </span>
            )}
          </button>
        ))}
      </div>

      <div className="sidebar-footer">
        <div className="sidebar-user" id="sidebar-user">
          {rotuloUsuario(usuario)}
        </div>
        Dados sincronizados na nuvem,
        <br />
        por login.
      </div>
    </aside>
  );
}
