import UIKit
import RoomPlan
import ARKit

/// Ecrã inicial: explica o fluxo e abre um novo levantamento.
final class StartViewController: UIViewController {

    override func viewDidLoad() {
        super.viewDidLoad()
        title = "Levantamento LiDAR 1.4"
        view.backgroundColor = .systemBackground

        let info = UILabel()
        info.numberOfLines = 0
        info.font = .preferredFont(forTextStyle: .callout)
        info.textColor = .secondaryLabel
        info.text = """
        1 · LEVANTAMENTO COMPLETO — todas as divisões numa só passagem. O iPhone reconhece paredes, portas e janelas e, ao mesmo tempo, grava a nuvem de pontos ancorada (deriva corrigida no fim). Termine cada divisão, passe à seguinte sem parar e, no fim, volte ao ponto de partida para fechar a volta. Depois escolhe o sentido das portas e introduz as medidas mestras (à mão ou pelo Bosch).

        2 · NUVEM DE PONTOS HD — só a nuvem, com a malha colorida por tipo de superfície durante a captura. Útil para repetir uma zona com mais detalhe.

        MEDIDOR LASER — teste da ligação Bluetooth ao Bosch PLR 50 C. Faça 3 medidas conhecidas e partilhe o registo.
        """

        let button = UIButton(type: .system)
        var config = UIButton.Configuration.filled()
        config.title = "1 · Levantamento completo"
        config.cornerStyle = .large
        config.buttonSize = .large
        button.configuration = config
        button.addTarget(self, action: #selector(startSurvey), for: .touchUpInside)

        let hdButton = UIButton(type: .system)
        var hdConfig = UIButton.Configuration.tinted()
        hdConfig.title = "2 · Só nuvem de pontos HD"
        hdConfig.cornerStyle = .large
        hdConfig.buttonSize = .large
        hdButton.configuration = hdConfig
        hdButton.addTarget(self, action: #selector(startPointCloud), for: .touchUpInside)

        let laserButton = UIButton(type: .system)
        var lConfig = UIButton.Configuration.gray()
        lConfig.title = "Medidor laser (Bluetooth)"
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
        let stack = UIStackView(arrangedSubviews: [button, hdButton, laserButton, footer, info])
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
