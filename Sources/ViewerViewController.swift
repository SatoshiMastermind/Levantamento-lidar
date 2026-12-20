import UIKit
import WebKit

/// Mostra o visualizador 3D (nuvem_3D.html) de um levantamento.
final class ViewerViewController: UIViewController {
    private let file: URL
    private let web = WKWebView()

    init(file: URL) { self.file = file; super.init(nibName: nil, bundle: nil) }
    required init?(coder: NSCoder) { fatalError() }

    override func viewDidLoad() {
        super.viewDidLoad()
        title = SurveysListViewController.nome(file.deletingLastPathComponent()) ?? "Nuvem 3D"
        view.backgroundColor = .black
        web.isOpaque = false
        web.backgroundColor = .black
        web.scrollView.isScrollEnabled = false
        web.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(web)
        NSLayoutConstraint.activate([
            web.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor),
            web.bottomAnchor.constraint(equalTo: view.bottomAnchor),
            web.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            web.trailingAnchor.constraint(equalTo: view.trailingAnchor)
        ])
        navigationItem.rightBarButtonItem = UIBarButtonItem(barButtonSystemItem: .action, target: self, action: #selector(partilhar))
        web.loadFileURL(file, allowingReadAccessTo: file.deletingLastPathComponent())
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        navigationController?.setNavigationBarHidden(false, animated: animated)
    }

    @objc private func partilhar() {
        let a = UIActivityViewController(activityItems: [file], applicationActivities: nil)
        a.popoverPresentationController?.barButtonItem = navigationItem.rightBarButtonItem
        present(a, animated: true)
    }
}

/// Lista dos levantamentos guardados que têm visualizador 3D.
final class SurveysListViewController: UITableViewController {
    private var items: [URL] = []

    override func viewDidLoad() {
        super.viewDidLoad()
        title = "Levantamentos"
        tableView.register(UITableViewCell.self, forCellReuseIdentifier: "c")
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        navigationController?.setNavigationBarHidden(false, animated: animated)
        let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        let all = (try? FileManager.default.contentsOfDirectory(at: docs, includingPropertiesForKeys: nil)) ?? []
        items = all.filter { FileManager.default.fileExists(atPath: $0.appendingPathComponent("nuvem_3D.html").path) }
            .sorted { $0.lastPathComponent > $1.lastPathComponent }
        tableView.reloadData()
    }

    override func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int { max(items.count, 1) }

    override func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        let c = tableView.dequeueReusableCell(withIdentifier: "c", for: indexPath)
        var cfg = c.defaultContentConfiguration()
        if items.isEmpty {
            cfg.text = "Ainda não há levantamentos com nuvem 3D (versão 2.5 ou posterior)."
            cfg.textProperties.color = .secondaryLabel
            c.accessoryType = .none
        } else {
            let pasta = items[indexPath.row]
            let data = pasta.lastPathComponent.replacingOccurrences(of: "_", with: " ")
            if let nome = Self.nome(pasta) {
                cfg.text = nome; cfg.secondaryText = data
            } else {
                cfg.text = data; cfg.secondaryText = "Deslize para a esquerda para dar um nome"
            }
            cfg.secondaryTextProperties.color = .secondaryLabel
            cfg.image = UIImage(systemName: "cube.transparent")
            c.accessoryType = .disclosureIndicator
        }
        c.contentConfiguration = cfg
        return c
    }

    /// Nome do projeto guardado em projeto.txt dentro da pasta do levantamento (a pasta mantém a data).
    static func nome(_ pasta: URL) -> String? {
        guard let t = try? String(contentsOf: pasta.appendingPathComponent("projeto.txt"), encoding: .utf8) else { return nil }
        let n = t.trimmingCharacters(in: .whitespacesAndNewlines); return n.isEmpty ? nil : n
    }

    private func renomear(_ i: Int) {
        let pasta = items[i]
        let a = UIAlertController(title: "Nome do levantamento", message: "Por exemplo: Moradia Silva — rés-do-chão", preferredStyle: .alert)
        a.addTextField { tf in tf.text = Self.nome(pasta); tf.placeholder = "Projeto / piso"; tf.autocapitalizationType = .sentences; tf.clearButtonMode = .whileEditing }
        a.addAction(UIAlertAction(title: "Cancelar", style: .cancel))
        a.addAction(UIAlertAction(title: "Guardar", style: .default) { [weak self] _ in
            let novo = (a.textFields?.first?.text ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            let antigo = Self.nome(pasta) ?? pasta.lastPathComponent
            try? novo.write(to: pasta.appendingPathComponent("projeto.txt"), atomically: true, encoding: .utf8)
            // atualizar também o título dentro do visualizador 3D
            let html = pasta.appendingPathComponent("nuvem_3D.html")
            if !novo.isEmpty, var h = try? String(contentsOf: html, encoding: .utf8) {
                h = h.replacingOccurrences(of: "Nuvem 3D — \(antigo)", with: "Nuvem 3D — \(novo)")
                try? h.write(to: html, atomically: true, encoding: .utf8)
            }
            self?.tableView.reloadRows(at: [IndexPath(row: i, section: 0)], with: .automatic)
        })
        present(a, animated: true)
    }

    override func tableView(_ tableView: UITableView, trailingSwipeActionsConfigurationForRowAt indexPath: IndexPath) -> UISwipeActionsConfiguration? {
        guard !items.isEmpty else { return nil }
        let r = UIContextualAction(style: .normal, title: "Renomear") { [weak self] _, _, done in self?.renomear(indexPath.row); done(true) }
        r.backgroundColor = .systemBlue; r.image = UIImage(systemName: "pencil")
        return UISwipeActionsConfiguration(actions: [r])
    }

    override func tableView(_ tableView: UITableView, contextMenuConfigurationForRowAt indexPath: IndexPath, point: CGPoint) -> UIContextMenuConfiguration? {
        guard !items.isEmpty else { return nil }
        return UIContextMenuConfiguration(identifier: nil, previewProvider: nil) { _ in
            UIMenu(children: [UIAction(title: "Renomear", image: UIImage(systemName: "pencil")) { [weak self] _ in self?.renomear(indexPath.row) }])
        }
    }

    override func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
        tableView.deselectRow(at: indexPath, animated: true)
        guard !items.isEmpty else { return }
        navigationController?.pushViewController(ViewerViewController(file: items[indexPath.row].appendingPathComponent("nuvem_3D.html")), animated: true)
    }
}
