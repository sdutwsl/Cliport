import UIKit
import UniformTypeIdentifiers

// One explicit, file-protected draft in the app group. No network traffic from the extension.
final class ShareViewController: UIViewController {
  private let message = UILabel()

  override func viewDidLoad() {
    super.viewDidLoad()
    view.backgroundColor = .systemBackground
    message.text = "正在读取分享的文本…"
    message.numberOfLines = 0
    message.textAlignment = .center
    let finish = UIButton(type: .system)
    finish.setTitle("完成", for: .normal)
    finish.addTarget(self, action: #selector(close), for: .touchUpInside)
    let stack = UIStackView(arrangedSubviews: [message, finish])
    stack.spacing = 22
    stack.axis = .vertical
    stack.translatesAutoresizingMaskIntoConstraints = false
    view.addSubview(stack)
    NSLayoutConstraint.activate([
      stack.centerYAnchor.constraint(equalTo: view.centerYAnchor),
      stack.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 24),
      stack.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -24)
    ])
    let text = UTType.plainText.identifier
    guard let item = extensionContext?.inputItems.first as? NSExtensionItem,
          let provider = item.attachments?.first(where: { $0.hasItemConformingToTypeIdentifier(text) })
    else {
      message.text = "仅支持纯文本"
      return
    }
    provider.loadItem(forTypeIdentifier: text, options: nil) { [weak self] value, _ in
      DispatchQueue.main.async {
        guard let string = value as? String, string.utf8.count <= 1024 * 1024,
              let dir = FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: "group.dev.sdutwsl.cliport")
        else {
          self?.message.text = "无法导入文本，请确认内容小于 1 MiB 且已配置 App Group"
          return
        }
        do {
          let destination = dir.appendingPathComponent("draft.txt")
          try Data(string.utf8).write(to: destination, options: [.atomic, .completeFileProtection])
          self?.message.text = "已存为草稿。请在两分钟内打开 Cliport，确认并发送。"
        } catch {
          self?.message.text = "无法保存草稿"
        }
      }
    }
  }

  @objc private func close() {
    extensionContext?.completeRequest(returningItems: nil)
  }
}
