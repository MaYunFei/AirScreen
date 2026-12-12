import AppKit

protocol VideoSavePicker {
    func choose(window: NSWindow, name: String, completion: @escaping (URL?) -> Void)
}

final class SystemVideoSavePicker: VideoSavePicker {
    func choose(window: NSWindow, name: String, completion: @escaping (URL?) -> Void) {
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.mpeg4Movie]
        panel.nameFieldStringValue = name
        panel.accessoryView = NSTextField(wrappingLabelWithString: L("HLS 将保存最高可用清晰度和默认音轨。若片源依赖手机，请保持手机连接。"))
        panel.beginSheetModal(for: window) { answer in
            completion(answer == .OK ? panel.url : nil)
        }
    }
}
