import UIKit
import AVFoundation

final class ViewController: UIViewController, UITextFieldDelegate {
    private let jitter = JitterBuffer(targetDepth: 6)
    private let receiver = UdpReceiver()
    private lazy var player = AudioPlayer(jitter: jitter)
    private var listening = false
    private var timer: Timer?
    private let bufferChoices = [4, 6, 10]            // paket (≈ 27 / 40 / 67 ms)

    private let ipLabel = UILabel()
    private let portField = UITextField()
    private let bufferControl = UISegmentedControl(items: ["4 pkt", "6 pkt", "10 pkt"])
    private let toggleButton = UIButton(type: .system)
    private let bufferBar = UIProgressView(progressViewStyle: .default)
    private let statusLabel = UILabel()

    override var preferredStatusBarStyle: UIStatusBarStyle { return .lightContent }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = UIColor(red: 0.07, green: 0.07, blue: 0.09, alpha: 1)
        buildUI()
        refresh()
        timer = Timer.scheduledTimer(withTimeInterval: 0.25, repeats: true) { [weak self] _ in self?.refresh() }
        let tap = UITapGestureRecognizer(target: view, action: #selector(UIView.endEditing(_:)))
        tap.cancelsTouchesInView = false
        view.addGestureRecognizer(tap)
    }

    // MARK: UI
    private func caption(_ text: String) -> UILabel {
        let l = UILabel(); l.text = text
        l.font = .systemFont(ofSize: 13, weight: .medium)
        l.textColor = UIColor(white: 0.6, alpha: 1)
        return l
    }

    private func buildUI() {
        let title = UILabel()
        title.text = "Wireless DAC"
        title.font = .boldSystemFont(ofSize: 28)
        title.textColor = .white

        ipLabel.numberOfLines = 0
        ipLabel.font = .monospacedDigitSystemFont(ofSize: 17, weight: .semibold)
        ipLabel.textColor = UIColor(red: 0.4, green: 0.9, blue: 0.5, alpha: 1)

        portField.text = "50005"
        portField.keyboardType = .numberPad
        portField.borderStyle = .roundedRect
        portField.textAlignment = .center
        portField.delegate = self

        bufferControl.selectedSegmentIndex = 1
        bufferControl.addTarget(self, action: #selector(bufferChanged), for: .valueChanged)

        toggleButton.setTitle("Start Listening", for: .normal)
        toggleButton.setTitleColor(.white, for: .normal)
        toggleButton.titleLabel?.font = .boldSystemFont(ofSize: 18)
        toggleButton.backgroundColor = UIColor(red: 0.1, green: 0.45, blue: 0.95, alpha: 1)
        toggleButton.layer.cornerRadius = 10
        toggleButton.addTarget(self, action: #selector(toggle), for: .touchUpInside)

        bufferBar.trackTintColor = UIColor(white: 0.2, alpha: 1)

        statusLabel.numberOfLines = 0
        statusLabel.font = .monospacedDigitSystemFont(ofSize: 13, weight: .regular)
        statusLabel.textColor = UIColor(white: 0.85, alpha: 1)

        let stack = UIStackView(arrangedSubviews: [
            title,
            caption("IP iPhone ini (masukkan di aplikasi Android)"), ipLabel,
            caption("Port UDP"), portField,
            caption("Jitter buffer"), bufferControl,
            toggleButton,
            caption("Level buffer"), bufferBar,
            statusLabel
        ])
        stack.axis = .vertical
        stack.spacing = 10
        stack.setCustomSpacing(18, after: title)
        stack.setCustomSpacing(18, after: bufferControl)
        stack.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(stack)
        let g = view.safeAreaLayoutGuide
        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: g.topAnchor, constant: 16),
            stack.leadingAnchor.constraint(equalTo: g.leadingAnchor, constant: 20),
            stack.trailingAnchor.constraint(equalTo: g.trailingAnchor, constant: -20),
            toggleButton.heightAnchor.constraint(equalToConstant: 52),
            portField.heightAnchor.constraint(equalToConstant: 40)
        ])
    }

    // MARK: actions
    @objc private func bufferChanged() {
        jitter.setTarget(bufferChoices[bufferControl.selectedSegmentIndex])
    }

    @objc private func toggle() { listening ? stopListening() : startListening() }

    private func startListening() {
        guard let p = UInt16(portField.text ?? ""), p > 0 else { alert("Port tidak valid"); return }
        view.endEditing(true)
        jitter.reset()
        jitter.setTarget(bufferChoices[bufferControl.selectedSegmentIndex])
        do {
            try player.start()
            let j = jitter
            try receiver.start(port: p) { seq, data in j.push(seq: seq, payload: data) }
        } catch {
            player.stop()
            alert(error.localizedDescription)
            return
        }
        listening = true
        portField.isEnabled = false
        toggleButton.setTitle("Stop Listening", for: .normal)
        toggleButton.backgroundColor = UIColor(red: 0.85, green: 0.25, blue: 0.25, alpha: 1)
    }

    private func stopListening() {
        receiver.stop()
        player.stop()
        jitter.reset()
        listening = false
        portField.isEnabled = true
        toggleButton.setTitle("Start Listening", for: .normal)
        toggleButton.backgroundColor = UIColor(red: 0.1, green: 0.45, blue: 0.95, alpha: 1)
    }

    private func refresh() {
        let addrs = NetworkInfo.localIPv4()
        ipLabel.text = addrs.isEmpty ? "Tidak terhubung ke Wi‑Fi/Hotspot"
                                     : addrs.map { "\($0.name): \($0.ip)" }.joined(separator: "\n")
        let s = jitter.snapshot()
        let ms = Double(s.depth) * 320.0 / 48.0
        bufferBar.progress = min(1, Float(s.depth) / Float(max(1, s.target * 2)))
        let route = AVAudioSession.sharedInstance().currentRoute.outputs.first?.portName ?? "-"
        statusLabel.text = """
        Status    : \(listening ? "Mendengarkan :\(portField.text ?? "")" : "Berhenti")
        Buffer    : \(s.depth)/\(s.target) paket (≈\(Int(ms)) ms)
        Diterima  : \(s.received)
        Hilang    : \(s.lost)   Telat: \(s.late)
        Underrun  : \(s.underruns)   Overflow: \(s.overflows)   Reset: \(s.resets)
        Output    : \(route)
        """
    }

    private func alert(_ msg: String) {
        let a = UIAlertController(title: "Wireless DAC", message: msg, preferredStyle: .alert)
        a.addAction(UIAlertAction(title: "OK", style: .default))
        present(a, animated: true)
    }
}
