import UIKit
import RoomPlan
import ARKit

/// Ecrã inicial: explica o fluxo e abre um novo levantamento.
final class StartViewController: UIViewController {

    override func viewDidLoad() {
        super.viewDidLoad()
        title = "Levantamento LiDAR 1.8"
        view.backgroundColor = .systemBackground

        let info = UILabel()
        info.numberOfLines = 0
        info.font = .preferredFont(forTextStyle: .callout)
        info.textColor = .secondaryLabel
        info.text = """
        1. Toque em "Novo levantamento" e percorra a casa devagar, a 0,5–3,5 m das paredes, apontando de frente para elas. A malha colorida mostra o que já está captado.
        2. Passe duas vezes nas zonas importantes. Nos corredores e casas de banho, recue e aponte de frente para cada parede. Se aparecer o aviso vermelho, volte a uma zona já captada.
        3. Ligue o Bosch (botão no ecrã de captura). Ao disparar, segure o telemóvel apontado na MESMA direção do laser (mira amarela no centro). Meça 2 paredes por divisão, em parede lisa.
        4. No fim, volte ao ponto de partida para fechar a volta e toque em Concluir. Envie o ZIP.
        """

        let button = UIButton(type: .system)
        var config = UIButton.Configuration.filled()
        config.title = "Novo levantamento"
        config.cornerStyle = .large
        config.buttonSize = .large
        button.configuration = config
        button.addTarget(self, action: #selector(startPointCloud), for: .touchUpInside)

        let hdButton = UIButton(type: .system)
        var hdConfig = UIButton.Configuration.tinted()
        hdConfig.title = "2 · Só nuvem de pontos HD"
        hdConfig.cornerStyle = .large
        hdConfig.buttonSize = .large
        hdButton.configuration = hdConfig
        hdButton.addTarget(self, action: #selector(startPointCloud), for: .touchUpInside)

        let laserButton = UIButton(type: .system)
        var lConfig = UIButton.Configuration.gray()
        lConfig.title = "Testar medidor laser"
        lConfig.cornerStyle = .large
        lConfig.buttonSize = .large
        laserButton.configuration = lConfig
        laserButton.addAction(UIAction { [weak self] _ in
            self?.navigationController?.pushViewController(LaserTestViewController(), animated: true)
        }, for: .touchUpInside)

        let footer = UILabel()
        footer.numberOfLines = 0
        footer.font = .preferredFont(forTextStyle: .footnote)
        footer.textColor = .tertiaryLabel
        footer.text = "Os levantamentos ficam na app Ficheiros › No meu iPhone › Levantamento LiDAR."

        // Botões primeiro (sempre visíveis), instruções por baixo, tudo dentro de um scroll.
        let stack = UIStackView(arrangedSubviews: [button, laserButton, footer, info])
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
            hdButton.isEnabled = false
            footer.text = "Nuvem de pontos HD indisponível: este dispositivo não fornece profundidade LiDAR."
            footer.textColor = .systemOrange
        }
        if !RoomCaptureSession.isSupported {
            button.isEnabled = false
            hdButton.isEnabled = false
            footer.text = "Este dispositivo não tem LiDAR compatível. É necessário iPhone Pro / iPad Pro com LiDAR e iOS 17 ou superior."
            footer.textColor = .systemRed
        }
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        navigationController?.setNavigationBarHidden(false, animated: animated)
    }

    @objc private func startSurvey() {
        navigationController?.pushViewController(ScanViewController(), animated: true)
    }

    @objc private func startPointCloud() {
        navigationController?.pushViewController(PointCloudViewController(), animated: true)
    }
}
