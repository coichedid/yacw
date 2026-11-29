<p align="center"><img src="docs/images/icon.png" alt="Ícone do YACW" width="96"></p>

# YACW

**Yet Another Claude Watcher — a macOS menu bar meter for Claude usage limits**

[English](README.md)

App de barra de menu do macOS que mostra quanto dos seus limites de uso do Claude você já gastou — janelas de 5 horas e de 7 dias, quando renovam, saldo pré-pago — e um painel com as sessões do Claude Code mais caras, mais recentes e mais longas.

> **Não oficial.** O YACW é um projeto independente, **sem afiliação, endosso ou patrocínio da Anthropic**. "Claude" é marca da Anthropic; este projeto não usa logotipos da Anthropic nem do Claude. Veja [Avisos](#avisos).

![Barra de menu](docs/images/menubar.png)

<p><img src="docs/images/popover.png" alt="Popover" width="340">

![Painel estendido](docs/images/extended.png)

*As capturas usam o modo demonstração (dados sintéticos).*

## Recursos
- Rótulo na barra de menu como `Claude S: 64% W: 23%`, colorido por faixa (verde < 70, amarelo 70–89, vermelho ≥ 90). O prefixo pode ser "Claude" (padrão), "YACW" ou oculto; o saldo pode ser acrescentado.
- Popover: janelas de 5h e 7 dias com horário e contagem regressiva de renovação, projeção de ritmo (só alerta quando o esgotamento é realmente provável), saldo de créditos pré-pagos com limiares amarelo/vermelho configuráveis, parcela da semana por produto, acerto de cache, estado das fontes.
- Painel estendido: rankings de sessões do Claude Code / Cowork (custo, recência, duração ativa) com título, origem e projeto, gráfico de custo diário, tokens por modelo e projeto, mapa de calor, filtros de período e origem, heurística de "atividade fora deste Mac".
- Fonte API (opcional): saldo de créditos da API no Console da Anthropic, ritmo de consumo e previsão de dias até zerar, calculados dos próprios snapshots do saldo; a barra de menu pode alternar entre a visão do Claude e a da API (`US$ 13,37 · ~8d`).
- Exportação do saldo (opcional): grava o saldo da API, o ritmo e a previsão num arquivo JSON local, numa pasta que você escolhe (por exemplo, para o Obsidian Sync levar a outra máquina).
- Consumo por agente e modelo (opcional): lê os arquivos diários de consumo que outro sistema (OpenClaw) sincroniza para uma pasta que você escolhe (somente leitura), com custo estimado, fatia do dia, mensagens e prompt médio por linha (⚠ acima de 100 mil tokens em modelos com faixa de prompt longo mais cara: o custo aparece como faixa mínimo–máximo), acerto de cache por agente e calibração informativa contra o saldo.
- Notificações em 50/75/90 % e na renovação, exportação CSV, iniciar no login.
- Modo demonstração com dados sintéticos para screenshots (`--demo`).

## Requisitos
macOS 14 (Sonoma) ou superior. Para compilar, Swift 5.9+ (as Command Line Tools bastam; Xcode não é necessário).

## Instalação
**Por release:** baixe `yacw-<versão>.zip` na página de Releases, descompacte e mova `YACW.app` para Aplicativos.

#### Primeira abertura
O app tem assinatura ad-hoc, então o macOS bloqueia a primeira abertura em outros Macs. Clique com o botão direito no `YACW.app`, escolha **Abrir** e confirme; ou, no Terminal:

```
xattr -dr com.apple.quarantine YACW.app
```
O YACW não é notarizado pela Apple (exige conta de desenvolvedor paga). O código-fonte é aberto: você pode auditá-lo e compilar localmente (`swift build` / `scripts/bundle.sh`).

**Pelo código:**
```
git clone <este repositório> && cd yacw
./scripts/bundle.sh          # gera YACW.app e dist/yacw-<versão>.zip
open YACW.app
```
Prévia com dados fictícios: `open YACW.app --args --demo`.

## Fontes de dados (detalhes em [docs/DATA_SOURCES.md](docs/DATA_SOURCES.md))
Funciona de imediato com os logs locais do Claude Code (sessões, custo estimado). Para os percentuais reais dos limites há duas opções:

1. **Fonte B — statusLine (sem login).** Instale o script pequeno de [scripts/README.md](scripts/README.md); os percentuais atualizam quando o Claude Code responde neste Mac.
2. **Fonte C — sua conta (opcional, desligada por padrão).** Percentuais exatos da conta toda (chat, Cowork, outras máquinas), gasto e saldo pré-pago.

3. **Fonte API — créditos do Console da Anthropic (opcional, desligada por padrão).** Saldo, ritmo e previsão dos créditos da API (separados do plano do claude.ai).

### Configurando a fonte API
1. Em Configurações, ligue "Fonte API Anthropic", clique em **Entrar no Console** e faça login em `platform.claude.com` na janela do próprio app (é um login separado do claude.ai).
2. Digite o ID da organização. Para achá-lo: abra o Console, vá em Billing, abra as ferramentas do navegador (aba Rede) e olhe as chamadas para `https://platform.claude.com/api/organizations/<id>/…`; o ID é o trecho depois de `organizations/`. Ele fica só nas preferências do app; nunca o cole em issues públicas. O endpoint não é documentado e pode mudar sem aviso.
3. Escolha o intervalo de leitura (padrão 5 min, mínimo 1 min) e como a barra de menu alterna (ou fixe uma das visões). Detalhes e ressalvas: [docs/DATA_SOURCES.md](docs/DATA_SOURCES.md).

### Exportar o saldo (opcional, desligado por padrão)
Configurações > "API Anthropic" > "SAÍDA · Exportar saldo da API": escolha uma **pasta de exportação** (vazia = desligada; o app nunca cria pastas) e um **nome de arquivo** (padrão `yacw_balance.md`; só um nome terminado em `.md`, sem separadores de caminho nem curingas; se a pasta for a mesma do consumo, um nome que case com o padrão de consumo é recusado). Com a fonte API ligada, o app grava ali um arquivo JSON (escrita atômica; na hora quando o saldo, o estado ou uma configuração muda, senão no máximo a cada 15 min). Uma leitura que falha mantém o último `balance` conhecido e o `balance_read_at` original; `generated_at` é sempre a hora da gravação. Esquema versão 1, só estes campos: `schema_version`, `generated_at`, `balance_read_at`, `state`, `currency`, `balance`, `burn_per_day_24h`, `burn_per_day_7d`, `days_to_zero` (`null` quando desconhecido). `state` é um de `ok`, `no_consumption`, `insufficient_data`, `awaiting_first_read`, `stale`, `session_expired`, `endpoint_changed`, `offline`, `http_error`, `error`. Exemplo: [docs/samples/yacw-balance.example.md](docs/samples/yacw-balance.example.md). **Privacidade:** o saldo sai do app como um arquivo local e pode ser copiado por qualquer ferramenta de sincronização que você ponha nessa pasta (Obsidian Sync, iCloud, Dropbox…). Veja [SECURITY.md](SECURITY.md).

### Consumo por agente (opcional)
Configurações > "Consumo por agente": escolha a pasta onde caem os arquivos diários de consumo e, se preciso, mude o padrão do nome (padrão `consumption_*.md`; o conteúdo precisa ser JSON, `schema_version` 1). O app só lê. Os custos são **estimativas** de uma tabela de preços não verificada (`pricing-api.json`); o painel marca os dias parciais, desatualizados ou em formato desconhecido. O dia UTC fecha às 21h no horário de Brasília. Formato e regras: [docs/DATA_SOURCES.md](docs/DATA_SOURCES.md).

### Configurando a fonte C
1. Em Configurações (no popover), ligue "Fonte C" e clique em **Entrar** para fazer login no claude.ai na janela do próprio app.
2. No navegador, abra `claude.ai/settings/usage`, DevTools > Network > Fetch/XHR, recarregue e copie a URL da chamada que termina em `/usage`. Ela tem a forma `https://claude.ai/api/organizations/<id-da-sua-organização>/usage`.
3. Cole em "URL de uso". A URL de créditos é derivada dela (`…/prepaid/credits`, formato observado em uma conta — cole explicitamente se a sua for diferente).

As URLs contêm o ID da sua organização: ficam só nas preferências do app, nunca empacotadas nem versionadas. Não as cole em issues públicas. Os endpoints não são documentados e podem mudar — veja as limitações.

## Privacidade e segurança
Somente leitura, sem telemetria. O app nunca lê cookies do navegador, nunca pede sua senha nem chave de API, e nunca grava token ou cookie: o login fica no WebView do próprio app e as consultas rodam dentro dele. Só há tráfego de rede para as fontes que você ligar: `claude.ai` (fonte C) e `platform.claude.com` (fonte API). Detalhes: [SECURITY.md](SECURITY.md).

## Limitações conhecidas
- Os rankings cobrem **apenas sessões com log local** (Claude Code e Cowork neste Mac). Chats do claude.ai, Projects, tarefas agendadas na nuvem e outras máquinas não deixam log local; aparecem só como porcentagem da janela da conta.
- A fonte API lê um endpoint **não documentado** do Console e deriva o ritmo dos próprios snapshots do saldo (nenhuma API oficial de custo é usada); precisa de algumas horas de histórico para prever.
- Os percentuais da fonte C dependem de **endpoints não documentados** que podem mudar ou ser restringidos a qualquer momento; nesse caso o app mostra "endpoint mudou" e volta para a fonte B.
- **Os custos são estimativas** (tokens × preços públicos), tipicamente alguns por cento abaixo da contabilidade do próprio Claude Code. Em assinatura servem de régua relativa, não de cobrança.
- A fonte B só atualiza enquanto o Claude Code responde.
- A interface está em português do Brasil.
- Testes: a lista completa roda com `swift run yacw-cli selftest` (funciona só com Command Line Tools). `swift test` roda as mesmas verificações por um wrapper XCTest, que exige Xcode / runner de CI; com apenas Command Line Tools não há XCTest nem Swift Testing, então não migrei para Swift Testing. O CI roda os dois.

## Avisos
- Não oficial, sem afiliação com a Anthropic. Nenhum logotipo da Anthropic ou do Claude é usado.
- Depende de endpoints não documentados e formatos locais que podem mudar ou ser restringidos; usar a fonte C pode contrariar os termos de serviço aplicáveis a você. **Uso por sua conta e risco**; os autores não respondem por restrições de conta nem outras consequências.
- Somente leitura: nunca altera sua conta, configurações ou logs (o script opcional de statusLine só edita uma configuração que você mesmo adiciona).

## Documentação
[Arquitetura](docs/ARCHITECTURE.md) · [Fontes de dados](docs/DATA_SOURCES.md) · [Decisões](docs/DECISIONS.md) · [Scripts](scripts/README.md) · [Contribuindo](CONTRIBUTING.md) · [Changelog](CHANGELOG.md)

## Licença
MIT — veja [LICENSE](LICENSE). Copyright (c) 2026 Clovis Chedid.
