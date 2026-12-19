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
        title = "Nuvem 3D"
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
            cfg.text = items[indexPath.row].lastPathComponent.replacingOccurrences(of: "_", with: " ")
            cfg.image = UIImage(systemName: "cube.transparent")
            c.accessoryType = .disclosureIndicator
        }
        c.contentConfiguration = cfg
        return c
    }

    override func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
        tableView.deselectRow(at: indexPath, animated: true)
        guard !items.isEmpty else { return }
        navigationController?.pushViewController(ViewerViewController(file: items[indexPath.row].appendingPathComponent("nuvem_3D.html")), animated: true)
    }
}
