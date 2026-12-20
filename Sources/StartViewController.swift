import UIKit
import RoomPlan
import ARKit

/// Ecrã inicial: explica o fluxo e abre um novo levantamento.
final class StartViewController: UIViewController {

    override func viewDidLoad() {
        super.viewDidLoad()
        title = "Levantamento LiDAR 3.1"
        view.backgroundColor = .systemBackground

        let info = UILabel()
        info.numberOfLines = 0
        info.font = .preferredFont(forTextStyle: .callout)
        info.textColor = .secondaryLabel
        info.text = """
        0. Antes de começar, afaste-se de objetos metálicos grandes durante uns segundos: a app usa a bússola para registar o norte.
        1. UMA VOLTA POR DIVISÃO: comece num canto e percorra as paredes devagar, a 0,5–3,5 m, apontando de frente para elas. Não volte atrás a repassar paredes. Termine no ponto onde começou.
        2. Passe à divisão seguinte pela porta, com a câmara destapada, e repita.
        3. Se aparecer "Zona já captada", avance: a app não grava repassagens (é isso que evita paredes duplicadas).
        4. Se aparecer o aviso vermelho, volte devagar a uma zona já captada até ele desaparecer.
        5. Bosch: ligue-o no ecrã de captura e, ao disparar, aponte o telemóvel na MESMA direção do laser (mira amarela). 2 medidas por divisão, em parede lisa; o pé-direito num sítio sem tapete.
        6. VÃOS: em cada porta, janela, roupeiro embutido, lareira e escada, ponha a mira no centro, toque em "Marcar vão" e escolha o tipo e marque as duas ombreiras do vão (janelas, portas e roupeiros: fica a largura e a posição exata na parede); nas portas de folha aponte à ombreira das DOBRADIÇAS (bola verde) e à do PUXADOR (bola vermelha) e diga se a folha abre para o seu lado. Depois marque as alturas: peitoril (janelas) e verga (bolas azuis), para cortes e alçados. Para registar a largura, toque no botão amarelo "Medir largura de V…" e só depois dispare o Bosch.
        7. Paredes que pareçam tortas: ative "Bosch: pontas de parede" e meça a mesma distância nas duas pontas (A e B).
        8. No fim, volte ao ponto de partida da casa, toque em Concluir e envie o ZIP.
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
