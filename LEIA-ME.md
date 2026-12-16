# Levantamento LiDAR — app própria para iPhone Pro

App de levantamento com o LiDAR do iPhone (13 Pro ou mais recente, iOS 17+), com dois modos de captura:

| Modo | O que capta | O que entrega |
|---|---|---|
| **1 · Planta** | Paredes, portas, janelas, aberturas e mobiliário reconhecidos pelo iPhone (RoomPlan), várias divisões ligadas na mesma sessão | `planta.dxf` (metros, layers, cotas), `planta.pdf` (paredes numeradas P1, P2…), `planta.json`, `divisoes_roomplan.json`, `modelo.usdz`, `malha_lidar.obj` |
| **2 · Nuvem de pontos HD** | Todos os pontos de alta confiança do sensor de profundidade, com cor e média de várias leituras (grelha de 2 cm), malha classificada (parede, chão, teto, porta, janela) e fotos com a posição da câmara | `nuvem_lidar.ply`, `malha_lidar.obj`, `fotos/*.jpg` + `fotos/poses.json`, `info.txt` |

Layers do DXF: `PAREDES`, `PORTAS`, `JANELAS`, `ABERTURAS`, `MOBILIARIO`, `COTAS`, `IDS`, `TEXTO`.
Abre em AutoCAD, ZWCAD, BricsCAD e LibreCAD. Para ter DWG, usa "Guardar como" e escolhe DWG.

---

## Parte A — Compilar a app no GitHub (grátis, sem Mac)

1. No GitHub, carrega em **New repository**, dá-lhe o nome `levantamento-lidar` e cria-o.
   - **Público:** compilações ilimitadas.
   - **Privado:** também funciona (o plano gratuito dá para cerca de 30 compilações por mês).
2. No repositório vazio, carrega em **uploading an existing file** e arrasta para lá **todo o conteúdo** desta pasta, incluindo a pasta `.github`. Depois carrega em **Commit changes**.
   - No Windows, se a pasta `.github` não aparecer, ativa no Explorador: Ver › Mostrar › Itens ocultos.
3. Abre o separador **Actions**. A compilação "Compilar app iPhone (IPA)" arranca sozinha e demora cerca de 5–10 min.
4. Quando ficar com o visto verde ✅, abre a compilação e, em **Artifacts**, descarrega **LevantamentoLiDAR-ipa**. É um .zip; extrai-o e encontras o `LevantamentoLiDAR.ipa`.
5. **Se aparecer um ❌ vermelho:** descarrega o artefacto `registo-compilacao` (ou copia as últimas linhas vermelhas do registo) e envia-mo. Eu corrijo o código. Como não posso compilar no meu ambiente, a primeira compilação pode precisar de um acerto.

## Parte B — Instalar no iPhone a partir do PC Windows

1. Instala o **iTunes** e o **iCloud** a partir do site da Apple (as versões "web", não as da Microsoft Store). O Sideloadly precisa deles.
2. Instala o **Sideloadly**, a partir de sideloadly.io.
3. Liga o iPhone ao PC por cabo e, no iPhone, toca em **Confiar neste computador**.
4. Abre o Sideloadly, arrasta o `LevantamentoLiDAR.ipa`, escreve o teu Apple ID e carrega em **Start**.
5. No iPhone:
   - **Definições › Privacidade e segurança › Modo de programador** › ativar. O iPhone reinicia.
   - **Definições › Geral › VPN e gestão de dispositivos** › o teu Apple ID › **Confiar**.
6. Com o Apple ID gratuito, a app funciona **7 dias**. Depois repete o passo 4: os levantamentos guardados mantêm-se. Com a conta de programador da Apple (99 $/ano), dura um ano.

## Parte C — Como fazer o levantamento

**Antes de começar:** acende todas as luzes, abre as portas interiores e retira o que estiver encostado às paredes, se for possível.

**Modo 1 · Planta**
1. Começa num canto da primeira divisão. Anda devagar ao longo das paredes, com o telemóvel à altura do peito, e aponta para os cantos, as portas e as janelas.
2. Carrega em **Terminar divisão** e espera pelo processamento.
3. Carrega em **Próxima divisão**, caminha até lá **sem tapar a câmara** e repete. É isto que mantém todas as divisões alinhadas entre si.
4. No fim, carrega em **Concluir levantamento**. A app gera um ZIP com tudo e mostra o PDF.

**Modo 2 · Nuvem de pontos HD**
1. Percorre o espaço devagar, a 1–3 m das paredes. O LiDAR é mais preciso até cerca de 4 m.
2. Passa **duas vezes** pelas zonas importantes (cantos, vãos, zonas de cozinha e casa de banho): cada passagem extra melhora a média dos pontos.
3. Aponta também para o chão e para o teto, para se poder medir o pé-direito.
4. Se aparecer um aviso amarelo, abranda ou aponta para uma zona com mais detalhe.
5. Carrega em **Concluir**.

**Medidas mestras (obrigatórias para o ajuste final)**
Com o medidor laser, mede **pelo menos 2 distâncias longas**, de preferência perpendiculares entre si (uma no comprimento e outra na largura da casa). Usa os números das paredes do `planta.pdf`, por exemplo:

```
DIV.1  P3 = 4,215 m  (parede a parede, interior, a meio da parede)
DIV.1  P4 = 3,480 m
Pé-direito DIV.1 = 2,615 m
```

## Parte D — Envio para o desenho final

Envia os **dois ZIP** (Planta e NuvemHD) e as medidas mestras. Eu:
1. Alinho a nuvem HD com a planta.
2. Corrijo a escala com as medidas mestras.
3. Endireito as paredes (ortogonalidade e paralelismo) com base nos pontos reais.
4. Desenho as espessuras das paredes e os vãos com peitoril e altura, e acrescento as cotas finais.
5. Entrego o DXF final, que guardas como DWG.
