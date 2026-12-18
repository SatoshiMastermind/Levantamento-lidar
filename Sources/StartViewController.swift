import UIKit
import RoomPlan
import ARKit

/// Ecrã inicial: explica o fluxo e abre um novo levantamento.
final class StartViewController: UIViewController {

    override func viewDidLoad() {
        super.viewDidLoad()
        title = "Levantamento LiDAR 1.1"
        view.backgroundColor = .systemBackground

        let info = UILabel()
        info.numberOfLines = 0
        info.font = .preferredFont(forTextStyle: .callout)
        info.textColor = .secondaryLabel
        info.text = """
        Faça os DOIS modos no mesmo espaço:

        1 · PLANTA — paredes, portas, janelas e mobiliário reconhecidos pelo iPhone. Divisão a divisão, sem parar a app entre divisões. Gera DXF com layers e cotas, PDF com paredes numeradas (P1, P2…), USDZ e JSON.

        2 · NUVEM DE PONTOS HD — todos os pontos de alta confiança do LiDAR (média de várias leituras), malha classificada (parede/chão/teto/porta/janela) e fotografias com a posição da câmara. É a base de máxima fidelidade.

        No fim, meça 2 ou mais medidas mestras com o laser (ex.: P3 = 4,215 m) e envie tudo para ajuste final.
        """

        let button = UIButton(type: .system)
        var config = UIButton.Configuration.filled()
        config.title = "1 · Planta (paredes, vãos, cotas)"
        config.cornerStyle = .large
        config.buttonSize = .large
        button.configuration = config
        button.addTarget(self, action: #selector(startSurvey), for: .touchUpInside)

        let hdButton = UIButton(type: .system)
        var hdConfig = UIButton.Configuration.tinted()
        hdConfig.title = "2 · Nuvem de pontos HD"
        hdConfig.cornerStyle = .large
        hdConfig.buttonSize = .large
        hdButton.configuration = hdConfig
        hdButton.addTarget(self, action: #selector(startPointCloud), for: .touchUpInside)

        let footer = UILabel()
        footer.numberOfLines = 0
        footer.font = .preferredFont(forTextStyle: .footnote)
        footer.textColor = .tertiaryLabel
        footer.text = "Os levantamentos ficam na app Ficheiros › No meu iPhone › Levantamento LiDAR."

        // Botões primeiro (sempre visíveis), instruções por baixo, tudo dentro de um scroll.
        let stack = UIStackView(arrangedSubviews: [button, hdButton, footer, info])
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
