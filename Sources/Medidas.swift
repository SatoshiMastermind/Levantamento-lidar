import UIKit
import RealityKit

/// Medidas do Bosch: cada uma fica identificada, pelo passo em curso ou pela pergunta "A que se refere?".
extension PointCloudViewController {

    func boschMeasured(_ m: Double) {
        guard let handler else { return }
        boschCount += 1
        let id = "M\(boschCount)"
        var tipo = "livre"
        var vao: String? = nil
        var perguntar = false
        var completou = false
        var passoFeito: VaoDraft.Passo? = nil
        if let a = armado, !(a.tipo == "pe_direito" && m < 1.5) {
            tipo = a.tipo; vao = a.vao; armado = nil
            completou = a.vao != nil
        } else if let d = draft {
            // no passo da ombreira (ou no fim, se ainda faltar) a leitura é a largura
            var passo = d.atual
            if passo == .ombreira || (passo == nil && d.valor(.largura) == nil) { passo = .largura }
            if let passo {
                vao = d.id
                tipo = passo.tipo
                draft?.bosch[passo] = m
                draft?.escritos[passo] = nil
                draft?.medidas.append(id)
                passoFeito = passo
            }
        } else {
            perguntar = panel == nil && presentedViewController == nil
        }
        let divisao = divisaoNome
        queue.async {
            handler.addLaser(m, tipo: tipo, vao: vao)
            if !divisao.isEmpty { handler.editMark(id) { mk in mk.divisao = divisao } }
        }
        valoresMedidas[id] = m
        if tipo == "pe_direito" {
            peMedidas.append((divisaoNome, m))
            refreshPe()
        }
        if tipo == "livre" { medidasLivres.insert(id) }
        if perguntar { perguntarMedida(id, m) }
        // medida recebida no passo que a pedia: segue sozinho
        if let passoFeito, let d = draft, d.atual != nil {
            if d.atual == passoFeito { avancar() } else { showPasso() }
        }
        if completou {
            closePanel()
            voltarAoFim()
        } else if draft == nil && elemento == nil && panel == nil && presentedViewController == nil {
            mostrarGuia()
        }
        mostrarMedida(id, m, tipo: tipo, vao: vao)
    }

    /// Depois de completar uma falta, reabre o ecrã final.
    func voltarAoFim() {
        voltarFim?.cancel()
        let work = DispatchWorkItem { [weak self] in
            guard let self, self.draft == nil, self.elemento == nil, self.panel == nil, self.presentedViewController == nil else { return }
            self.finishTapped()
        }
        voltarFim = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 3.2, execute: work)
    }

    // MARK: - Valor recebido do medidor

    /// Mostra em grande, durante 3 s, o valor que chegou, para se detetar logo uma leitura errada.
    private func mostrarMedida(_ id: String, _ m: Double, tipo: String, vao: String?) {
        boschCardWork?.cancel()
        boschCard?.removeFromSuperview()

        var destino = id
        if let vao, let passo = VaoDraft.Passo.de(tipo) { destino = "\(id) · \(passo.nome.lowercased()) de \(vao)" }
        if tipo == "pe_direito" { destino = "\(id) · pé-direito" }

        let valor = Tema.titulo("\(virgula(m)) m", size: 44)
        valor.textAlignment = .center
        let nota = Tema.nota(destino)
        nota.textAlignment = .center
        let anular = UIButton(type: .system)
        anular.configuration = Tema.botao("Medir outra vez", cheio: false)

        let card = UIStackView(arrangedSubviews: [valor, nota, anular])
        card.axis = .vertical
        card.spacing = 6
        card.isLayoutMarginsRelativeArrangement = true
        card.layoutMargins = UIEdgeInsets(top: 12, left: 20, bottom: 12, right: 20)
        let fundo = UIView()
        fundo.backgroundColor = Tema.fundo.withAlphaComponent(0.95)
        fundo.layer.cornerRadius = 22
        fundo.layer.borderWidth = 2
        fundo.layer.borderColor = Tema.laranja.cgColor
        fundo.translatesAutoresizingMaskIntoConstraints = false
        card.translatesAutoresizingMaskIntoConstraints = false
        fundo.addSubview(card)
        view.addSubview(fundo)
        NSLayoutConstraint.activate([
            card.topAnchor.constraint(equalTo: fundo.topAnchor),
            card.bottomAnchor.constraint(equalTo: fundo.bottomAnchor),
            card.leadingAnchor.constraint(equalTo: fundo.leadingAnchor),
            card.trailingAnchor.constraint(equalTo: fundo.trailingAnchor),
            fundo.centerXAnchor.constraint(equalTo: view.centerXAnchor),
            fundo.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor, constant: 130),
            fundo.widthAnchor.constraint(greaterThanOrEqualToConstant: 230)
        ])
        boschCard = fundo

        anular.addAction(UIAction { [weak self] _ in self?.anularMedida(id, m, tipo: tipo, vao: vao) }, for: .touchUpInside)
        haptic.notificationOccurred(.success)
        let work = DispatchWorkItem { [weak fundo] in fundo?.removeFromSuperview() }
        boschCardWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 3, execute: work)
    }

    private func anularMedida(_ id: String, _ m: Double, tipo: String, vao: String?) {
        guard let handler else { return }
        boschCardWork?.cancel()
        boschCard?.removeFromSuperview()
        voltarFim?.cancel()
        medidasLivres.remove(id)
        queue.async { handler.anularMedida(id, metros: m, vao: vao) }
        if tipo == "pe_direito", let i = peMedidas.lastIndex(where: { $0.metros == m }) {
            peMedidas.remove(at: i)
            if peMedidas.isEmpty { peButton.configuration = Tema.chip("Pé-direito  ›") } else { refreshPe() }
        }
        if let d = draft, d.id == vao, let passo = VaoDraft.Passo.de(tipo) {
            // voltar ao passo que pedia esta medida
            draft?.bosch[passo] = nil
            if let i = d.passos.firstIndex(of: passo), d.indice > i { draft?.indice = i }
            showPasso()
        } else if let vao, draft == nil, let passo = VaoDraft.Passo.de(tipo) {
            completarValor(vao, passo)
        } else if draft == nil && elemento == nil {
            closePanel()
        }
        showToast("\(id) anulada: volte a medir")
    }

    // MARK: - A que se refere?

    private func etiquetar(_ id: String, tipo: String, vao: String?) {
        guard let handler else { return }
        medidasLivres.remove(id)
        queue.async { handler.editMark(id) { mk in mk.tipo = tipo; mk.vao = vao } }
    }

    /// Fecha a pergunta e passa à medida seguinte que ainda não tenha dono.
    private func identificada() {
        closePanel()
        if !medidasLivres.isEmpty { perguntarProxima(); return }
        if voltarFimDepoisDeIdentificar { voltarFimDepoisDeIdentificar = false; finishTapped() }
    }

    func perguntarProxima() {
        let ordem = medidasLivres.sorted { (Int($0.dropFirst()) ?? 0) < (Int($1.dropFirst()) ?? 0) }
        guard let id = ordem.first, let m = valoresMedidas[id] else { return }
        perguntarMedida(id, m)
    }

    func perguntarMedida(_ id: String, _ m: Double) {
        let p = PainelView()
        p.add(Tema.titulo("\(id)  ·  \(virgula(m)) m", size: 30))
        p.add(Tema.nota("A que se refere?"))
        if let c = vaosFeitos.filter({ abs($0.largura - m) <= 0.06 }).min(by: { abs($0.largura - m) < abs($1.largura - m) }) {
            p.botao("Largura de \(c.id) (\(nomeCategoria(c.categoria)))", cheio: true) { [weak self] in
                self?.etiquetar(id, tipo: "largura_vao", vao: c.id); self?.identificada()
            }
        }
        p.botao("Largura ou comprimento da divisão") { [weak self] in
            self?.etiquetar(id, tipo: "divisao", vao: nil); self?.marcarPontas(id, m)
        }
        p.botao("Pé-direito") { [weak self] in
            guard let self else { return }
            self.etiquetar(id, tipo: "pe_direito", vao: nil)
            self.peMedidas.append((self.divisaoNome, m))
            self.refreshPe()
            self.identificada()
        }
        if !vaosFeitos.isEmpty {
            p.botao("De uma porta ou janela…") { [weak self] in self?.escolherVao(id, m) }
        }
        p.botao("Espessura de uma parede") { [weak self] in
            self?.etiquetar(id, tipo: "espessura", vao: nil); self?.marcarPontas(id, m)
        }
        p.botao("Outra coisa: marcar as pontas") { [weak self] in
            self?.etiquetar(id, tipo: "outra", vao: nil); self?.marcarPontas(id, m)
        }
        p.botao("Enganei-me: apagar") { [weak self] in
            self?.etiquetar(id, tipo: "anulada", vao: nil); self?.identificada()
        }
        p.botao("Decidir depois") { [weak self] in self?.voltarFimDepoisDeIdentificar = false; self?.closePanel() }
        showPanel(p)
    }

    private func escolherVao(_ id: String, _ m: Double) {
        let p = PainelView()
        p.add(Tema.titulo("De que vão?"))
        p.grelha(vaosFeitos.map { "\($0.id) \(nomeCategoria($0.categoria))" }, colunas: 2) { [weak self] t in
            self?.escolherCampo(id, m, vao: String(t.split(separator: " ").first ?? ""))
        }
        p.botao("‹ Voltar") { [weak self] in self?.perguntarMedida(id, m) }
        showPanel(p)
    }

    private func escolherCampo(_ id: String, _ m: Double, vao: String) {
        let campos: [VaoDraft.Passo] = [.largura, .altura, .peitoril, .distEsq, .distDir, .espessura]
        let p = PainelView()
        p.add(Tema.titulo("\(virgula(m)) m é…"))
        p.grelha(campos.map { $0.nome }, colunas: 2) { [weak self] t in
            guard let campo = campos.first(where: { $0.nome == t }) else { return }
            self?.etiquetar(id, tipo: campo.tipo, vao: vao)
            self?.identificada()
        }
        p.botao("‹ Voltar") { [weak self] in self?.escolherVao(id, m) }
        showPanel(p)
    }

    /// Onde foi tirada a medida: encosto do Bosch e ponto do laser.
    private func marcarPontas(_ id: String, _ m: Double, a: [Float]? = nil) {
        let p = PainelView()
        p.add(Tema.titulo(a == nil ? "Onde encostou o medidor?" : "Onde bateu o laser?"))
        p.add(Tema.nota("\(id) · \(virgula(m)) m. Aponte a mira e toque em Marcar."))
        p.botao("Marcar", cheio: true) { [weak self] in
            guard let self, let q = self.currentDepthPoint() else { return }
            self.addMarker(q, color: .systemYellow)
            guard let a else { self.marcarPontas(id, m, a: q); return }
            let ia = self.ancorar(a), ib = self.ancorar(q)
            if let handler = self.handler {
                self.queue.async {
                    handler.editMark(id) { mk in
                        mk.pontaA = a; mk.pontaB = q
                        var an = mk.ancoras ?? [:]
                        if let ia { an["A"] = ia }
                        if let ib { an["B"] = ib }
                        mk.ancoras = an
                    }
                }
            }
            self.identificada()
        }
        p.botao("Saltar") { [weak self] in self?.identificada() }
        showPanel(p)
    }

    // MARK: - Completar no fim

    /// A partir do ecrã final: completar ou corrigir logo o que falta.
    func completar(_ falta: String) {
        if falta.hasPrefix("Pé-direito") {
            armado = nil
            peDireitoTapped()
            return
        }
        if falta.hasPrefix("Nenhuma divisão") { divisaoTapped(); return }
        let id = String(falta.split(whereSeparator: { $0 == ":" || $0 == " " }).first ?? "")
        if id.hasPrefix("M") {
            if let m = valoresMedidas[id] { voltarFimDepoisDeIdentificar = true; perguntarMedida(id, m) }
            return
        }
        if falta.hasSuffix("lado do puxador") {
            let p = PainelView()
            p.add(Tema.titulo("\(id): de que lado está o puxador?"))
            p.add(Tema.nota("Visto de frente, do mesmo lado de onde marcou."))
            p.grelha(["◀ Esquerda", "Direita ▶"], colunas: 2) { [weak self] op in
                guard let self, let handler = self.handler else { return }
                let lado = op.contains("Esquerda") ? "esquerda" : "direita"
                self.queue.async { handler.setPuxador(id, lado) }
                self.closePanel()
                self.finishTapped()
            }
            p.botao("Cancelar") { [weak self] in self?.closePanel() }
            showPanel(p)
            return
        }
        if falta.hasSuffix("confirmar") {
            let p = PainelView()
            p.add(Tema.titulo("\(id): o que quer medir outra vez?"))
            p.add(Tema.nota(falta))
            let campos: [VaoDraft.Passo] = [.largura, .altura, .peitoril, .distEsq, .distDir]
            p.grelha(campos.map { $0.nome }, colunas: 2) { [weak self] t in
                if let campo = campos.first(where: { $0.nome == t }) { self?.completarValor(id, campo) }
            }
            p.botao("Está certo assim") { [weak self] in self?.closePanel() }
            showPanel(p)
            return
        }
        let campos: [(String, VaoDraft.Passo)] = [
            ("falta a largura", .largura), ("falta a altura", .altura), ("falta o peitoril", .peitoril),
            ("falta a distância à esquerda", .distEsq), ("falta a distância à direita", .distDir),
            ("falta a espessura da parede", .espessura)]
        if let campo = campos.first(where: { falta.hasSuffix($0.0) })?.1 { completarValor(id, campo) }
    }

    func completarValor(_ id: String, _ campo: VaoDraft.Passo) {
        let guardar: (Double) -> Void = { [weak self] v in
            guard let self, let handler = self.handler else { return }
            self.armado = nil
            self.queue.async { handler.setValor(id, campo.tipo, v) }
            self.closePanel()
            self.finishTapped()
        }
        let p = PainelView()
        p.add(Tema.titulo("\(campo.nome) de \(id)"))
        p.add(Tema.nota("Meça com o medidor, escolha ou escreva."))
        if laser.state != .ready {
            p.botao("Ligar o medidor", cheio: true) { [weak self] in self?.laser.connect() }
        }
        if !campo.atalhos.isEmpty {
            p.grelha(campo.atalhos, colunas: min(campo.atalhos.count, 4)) { op in guardar(Self.numero(op)) }
        }
        p.botao("Escrever medida") { [weak self] in
            self?.pedirNumero("\(campo.nome) de \(id)", exemplo: "0,90", minimo: campo.limites.0, maximo: campo.limites.1, guardar)
        }
        p.botao("Cancelar") { [weak self] in self?.armado = nil; self?.closePanel() }
        showPanel(p)
        armado = (campo.tipo, id)
    }
}
