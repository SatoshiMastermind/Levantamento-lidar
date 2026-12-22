import UIKit
import RoomPlan
import ARKit

/// Ecrã inicial: explica o fluxo e abre um novo levantamento.
final class StartViewController: UIViewController {

    override func viewDidLoad() {
        super.viewDidLoad()
        title = "Levantamento LiDAR 4.0"
        view.backgroundColor = .systemBackground

        let info = UILabel()
        info.numberOfLines = 0
        info.font = .preferredFont(forTextStyle: .callout)
        info.textColor = .secondaryLabel
        info.text = """
        1. Toque em Novo levantamento e escolha o tipo de espaço.
        2. Ao entrar numa divisão, toque em «Divisão». Percorra as paredes devagar, a 0,5–3,5 m, sem voltar atrás.
        3. «Marcar» para portas, janelas, pilares, quadros… siga os passos no ecrã.
        4. «Nota» para tudo o resto: fotografia e uma frase.
        5. Bosch ligado: cada medida pergunta a que se refere. O pé-direito tem campo próprio.
        6. No fim, volte ao ponto de partida e toque em Terminar.
        """

        let button = UIButton(type: .system)
        var config = UIButton.Configuration.filled()
        config.title = "Novo levantamento"
        config.cornerStyle = .large
        config.buttonSize = .large
        button.configuration = config
        button.addTarget(self, action: #selector(escolherTipo(_:)), for: .touchUpInside)

        let laserButton = UIButton(type: .system)
        var lConfig = UIButton.Configuration.gray()
        lConfig.title = "Testar medidor laser"
        lConfig.cornerStyle = .large
        lConfig.buttonSize = .large
        laserButton.configuration = lConfig
        laserButton.addAction(UIAction { [weak self] _ in
            self?.navigationController?.pushViewController(LaserTestViewController(), animated: true)
        }, for: .touchUpInside)

        let listButton = UIButton(type: .system)
        var liConfig = UIButton.Configuration.tinted()
        liConfig.title = "Ver levantamentos em 3D"
        liConfig.image = UIImage(systemName: "cube.transparent"); liConfig.imagePadding = 8
        liConfig.cornerStyle = .large
        liConfig.buttonSize = .large
        listButton.configuration = liConfig
        listButton.addAction(UIAction { [weak self] _ in
            self?.navigationController?.pushViewController(SurveysListViewController(style: .insetGrouped), animated: true)
        }, for: .touchUpInside)

        let footer = UILabel()
        footer.numberOfLines = 0
        footer.font = .preferredFont(forTextStyle: .footnote)
        footer.textColor = .tertiaryLabel
        footer.text = "Os levantamentos ficam na app Ficheiros › No meu iPhone › Levantamento LiDAR."

        // Botões primeiro (sempre visíveis), instruções por baixo, tudo dentro de um scroll.
        let stack = UIStackView(arrangedSubviews: [button, listButton, laserButton, footer, info])
        stack.axis = .vertical
        stack.spacing = 16
        stack.setCustomSpacing(24, after: footer)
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
            footer.text = "Nuvem de pontos HD indisponível: este dispositivo não fornece profundidade LiDAR."
            footer.textColor = .systemOrange
        }
        if !RoomCaptureSession.isSupported {
            button.isEnabled = false
            footer.text = "Este dispositivo não tem LiDAR compatível. É necessário iPhone Pro / iPad Pro com LiDAR e iOS 17 ou superior."
            footer.textColor = .systemRed
        }
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        navigationController?.setNavigationBarHidden(false, animated: animated)
    }

    @objc private func escolherTipo(_ sender: UIButton) {
        let a = UIAlertController(title: "Que espaço vai levantar?", message: nil, preferredStyle: .actionSheet)
        for tipo in ["Habitação", "Restauração", "Comércio / escritório"] {
            a.addAction(UIAlertAction(title: tipo, style: .default) { [weak self] _ in
                self?.navigationController?.pushViewController(PointCloudViewController(tipoEspaco: tipo), animated: true)
            })
        }
        a.addAction(UIAlertAction(title: "Cancelar", style: .cancel))
        a.popoverPresentationController?.sourceView = sender
        a.popoverPresentationController?.sourceRect = sender.bounds
        present(a, animated: true)
    }
}
