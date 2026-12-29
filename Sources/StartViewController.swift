import UIKit
import RoomPlan
import ARKit

/// Ecrã inicial: um botão para medir e a lista dos espaços, com o que falta em cada um.
final class StartViewController: UIViewController {

    private let lista = UIStackView()
    private let medir = UIButton(type: .system)
    private let aviso = UILabel()

    override func viewDidLoad() {
        super.viewDidLoad()
        title = "Levantamento LiDAR"
        view.backgroundColor = Tema.fundo
        overrideUserInterfaceStyle = .dark

        var config = UIButton.Configuration.filled()
        config.title = "Medir um espaço"
        config.image = UIImage(systemName: "plus", withConfiguration: UIImage.SymbolConfiguration(pointSize: 40, weight: .medium))
        config.imagePlacement = .top
        config.imagePadding = 12
        config.baseBackgroundColor = Tema.laranja
        config.baseForegroundColor = .black
        config.cornerStyle = .large
        medir.configuration = config
        medir.heightAnchor.constraint(equalToConstant: 170).isActive = true
        medir.addAction(UIAction { [weak self] _ in
            self?.navigationController?.pushViewController(PointCloudViewController(tipoEspaco: "Habitação"), animated: true)
        }, for: .touchUpInside)

        aviso.numberOfLines = 0
        aviso.font = .preferredFont(forTextStyle: .footnote)
        aviso.textColor = .systemOrange
        aviso.isHidden = true

        lista.axis = .vertical
        lista.spacing = 8

        let ajuda = UIButton(type: .system)
        var aConfig = UIButton.Configuration.plain()
        aConfig.title = "Como funciona?"
        aConfig.baseForegroundColor = Tema.laranja
        ajuda.configuration = aConfig
        ajuda.addAction(UIAction { [weak self] _ in self?.mostrarAjuda() }, for: .touchUpInside)

        let info = Bundle.main.infoDictionary
        let versao = Tema.nota("Versão \(info?["CFBundleShortVersionString"] as? String ?? "?") (\(info?["CFBundleVersion"] as? String ?? "?"))")
        versao.textAlignment = .center

        let stack = UIStackView(arrangedSubviews: [medir, aviso, lista, ajuda, versao])
        stack.axis = .vertical
        stack.spacing = 20
        stack.translatesAutoresizingMaskIntoConstraints = false

        let scroll = UIScrollView()
        scroll.translatesAutoresizingMaskIntoConstraints = false
        scroll.alwaysBounceVertical = true
        view.addSubview(scroll)
        scroll.addSubview(stack)

        NSLayoutConstraint.activate([
            scroll.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor),
            scroll.bottomAnchor.constraint(equalTo: view.bottomAnchor),
            scroll.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            scroll.trailingAnchor.constraint(equalTo: view.trailingAnchor),

            stack.topAnchor.constraint(equalTo: scroll.contentLayoutGuide.topAnchor, constant: 16),
            stack.bottomAnchor.constraint(equalTo: scroll.contentLayoutGuide.bottomAnchor, constant: -24),
            stack.leadingAnchor.constraint(equalTo: scroll.frameLayoutGuide.leadingAnchor, constant: 20),
            stack.trailingAnchor.constraint(equalTo: scroll.frameLayoutGuide.trailingAnchor, constant: -20)
        ])

        if !ARWorldTrackingConfiguration.supportsFrameSemantics(.sceneDepth) {
            aviso.text = "Nuvem de pontos HD indisponível: este dispositivo não fornece profundidade LiDAR."
            aviso.isHidden = false
        }
        if !RoomCaptureSession.isSupported {
            medir.isEnabled = false
            aviso.text = "Este dispositivo não tem LiDAR compatível. É necessário iPhone Pro / iPad Pro com LiDAR e iOS 17 ou superior."
            aviso.textColor = .systemRed
            aviso.isHidden = false
        }
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        navigationController?.setNavigationBarHidden(false, animated: animated)
        navigationController?.overrideUserInterfaceStyle = .dark
        montarLista()
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        if !UserDefaults.standard.bool(forKey: "ajudaVista") {
            UserDefaults.standard.set(true, forKey: "ajudaVista")
            mostrarAjuda()
        }
    }

    private func mostrarAjuda() {
        let ajuda = AjudaViewController()
        ajuda.onTestarMedidor = { [weak self] in
            self?.navigationController?.pushViewController(LaserTestViewController(), animated: true)
        }
        present(ajuda, animated: true)
    }

    private func recuperar(_ pasta: URL, botao: UIButton) {
        botao.isEnabled = false
        botao.configuration?.showsActivityIndicator = true
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            var resultado: ExportResult?
            if let r = LiDARSessionHandler.recuperar(pasta) {
                resultado = GravarLevantamento.gravar(handler: r.0, folder: pasta, transforms: r.1, nome: "",
                                                      tipoEspaco: "Habitação", checklist: [:], notasGerais: "",
                                                      loopClosed: false, recuperado: true)
            }
            let gravado = resultado
            DispatchQueue.main.async {
                guard let self else { return }
                self.montarLista()
                guard let resultado = gravado else {
                    let a = UIAlertController(title: "Não foi possível recuperar", message: "O rascunho está incompleto.", preferredStyle: .alert)
                    a.addAction(UIAlertAction(title: "OK", style: .default))
                    self.present(a, animated: true)
                    return
                }
                let partilha = UIActivityViewController(activityItems: resultado.shareItems, applicationActivities: nil)
                partilha.popoverPresentationController?.sourceView = self.view
                self.present(partilha, animated: true)
            }
        }
    }

    private func montarLista() {
        lista.arrangedSubviews.forEach { $0.removeFromSuperview() }
        let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        let todos = (try? FileManager.default.contentsOfDirectory(at: docs, includingPropertiesForKeys: nil)) ?? []
        let espacos = todos.filter { FileManager.default.fileExists(atPath: $0.appendingPathComponent("nuvem_3D.html").path) }
            .sorted { $0.lastPathComponent > $1.lastPathComponent }
        let porRecuperar = todos.filter {
            FileManager.default.fileExists(atPath: $0.appendingPathComponent(LiDARSessionHandler.nomeRascunho).path) &&
            !FileManager.default.fileExists(atPath: $0.appendingPathComponent("nuvem_3D.html").path)
        }.sorted { $0.lastPathComponent > $1.lastPathComponent }
        for pasta in porRecuperar.prefix(3) {
            let data = pasta.lastPathComponent.replacingOccurrences(of: "NuvemHD_", with: "").replacingOccurrences(of: "_", with: " ")
            let b = UIButton(type: .system)
            b.configuration = Tema.botao("Recuperar levantamento interrompido\n\(data)", cheio: true)
            b.addAction(UIAction { [weak self] _ in self?.recuperar(pasta, botao: b) }, for: .touchUpInside)
            lista.addArrangedSubview(b)
        }
        guard !espacos.isEmpty else { return }

        lista.addArrangedSubview(Tema.titulo("Os meus espaços", size: 20))
        for pasta in espacos.prefix(5) {
            let data = pasta.lastPathComponent.replacingOccurrences(of: "NuvemHD_", with: "").replacingOccurrences(of: "_", with: " ")
            var estado = data
            var cor = Tema.texto2
            if let d = try? Data(contentsOf: pasta.appendingPathComponent("faltas.json")),
               let faltas = try? JSONDecoder().decode([String].self, from: d) {
                estado = faltas.isEmpty ? "Completo" : (faltas.count == 1 ? "Falta 1 coisa" : "Faltam \(faltas.count) coisas")
                cor = faltas.isEmpty ? Tema.verde : Tema.laranja
            }
            var c = UIButton.Configuration.filled()
            c.title = SurveysListViewController.nome(pasta) ?? data
            c.subtitle = estado
            c.baseBackgroundColor = Tema.cartao
            c.baseForegroundColor = .white
            c.subtitleTextAttributesTransformer = UIConfigurationTextAttributesTransformer { atual in
                var novo = atual
                novo.foregroundColor = cor
                return novo
            }
            c.cornerStyle = .large
            let b = UIButton(type: .system)
            b.configuration = c
            b.contentHorizontalAlignment = .leading
            b.addAction(UIAction { [weak self] _ in
                let html = pasta.appendingPathComponent("nuvem_3D.html")
                self?.navigationController?.pushViewController(ViewerViewController(file: html), animated: true)
            }, for: .touchUpInside)
            lista.addArrangedSubview(b)
        }

        var t = UIButton.Configuration.plain()
        t.title = "Ver todos e mudar nomes"
        t.baseForegroundColor = Tema.laranja
        let todosBotao = UIButton(type: .system)
        todosBotao.configuration = t
        todosBotao.addAction(UIAction { [weak self] _ in
            self?.navigationController?.pushViewController(SurveysListViewController(style: .insetGrouped), animated: true)
        }, for: .touchUpInside)
        lista.addArrangedSubview(todosBotao)
    }
}

/// «Como funciona?»: três passos, mostrado sozinho na primeira utilização.
final class AjudaViewController: UIViewController {
    var onTestarMedidor: (() -> Void)?

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = Tema.fundo

        let stack = UIStackView()
        stack.axis = .vertical
        stack.spacing = 14
        stack.addArrangedSubview(Tema.titulo("Meça um espaço em 3 passos", size: 28))
        let passos = [("iphone", "1. Ande devagar", "Aponte o telemóvel às paredes, a toda a volta."),
                      ("door.left.hand.open", "2. Mostre as portas e janelas", "A app diz onde apontar e o que medir."),
                      ("checkmark", "3. Termine", "A app mostra o que falta antes de gravar.")]
        for (icone, titulo, texto) in passos {
            let imagem = UIImageView(image: UIImage(systemName: icone))
            imagem.tintColor = Tema.laranja
            imagem.contentMode = .scaleAspectFit
            imagem.widthAnchor.constraint(equalToConstant: 44).isActive = true
            let textos = UIStackView(arrangedSubviews: [Tema.titulo(titulo, size: 19), Tema.nota(texto)])
            textos.axis = .vertical
            textos.spacing = 4
            let linha = UIStackView(arrangedSubviews: [imagem, textos])
            linha.spacing = 14
            linha.alignment = .center
            stack.addArrangedSubview(linha)
        }
        stack.addArrangedSubview(Tema.nota("Os levantamentos ficam na app Ficheiros › No meu iPhone › Levantamento LiDAR."))

        let comecar = UIButton(type: .system)
        comecar.configuration = Tema.botao("Começar", cheio: true)
        comecar.addAction(UIAction { [weak self] _ in self?.dismiss(animated: true) }, for: .touchUpInside)
        let testar = UIButton(type: .system)
        testar.configuration = Tema.botao("Testar o medidor laser", cheio: false)
        testar.addAction(UIAction { [weak self] _ in
            let ir = self?.onTestarMedidor
            self?.dismiss(animated: true) { ir?() }
        }, for: .touchUpInside)
        let botoes = UIStackView(arrangedSubviews: [comecar, testar])
        botoes.axis = .vertical
        botoes.spacing = 8

        let scroll = UIScrollView()
        [scroll, botoes].forEach { $0.translatesAutoresizingMaskIntoConstraints = false; view.addSubview($0) }
        stack.translatesAutoresizingMaskIntoConstraints = false
        scroll.addSubview(stack)
        NSLayoutConstraint.activate([
            scroll.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor, constant: 24),
            scroll.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            scroll.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            scroll.bottomAnchor.constraint(equalTo: botoes.topAnchor, constant: -10),
            stack.topAnchor.constraint(equalTo: scroll.contentLayoutGuide.topAnchor),
            stack.bottomAnchor.constraint(equalTo: scroll.contentLayoutGuide.bottomAnchor),
            stack.leadingAnchor.constraint(equalTo: scroll.frameLayoutGuide.leadingAnchor, constant: 24),
            stack.trailingAnchor.constraint(equalTo: scroll.frameLayoutGuide.trailingAnchor, constant: -24),
            botoes.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 20),
            botoes.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -20),
            botoes.bottomAnchor.constraint(equalTo: view.safeAreaLayoutGuide.bottomAnchor, constant: -8)
        ])
    }
}
