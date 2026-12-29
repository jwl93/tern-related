import AppKit
import Foundation

private enum MarketPhase {
	case open
	case auction
	case closed
}

private struct Quote {
	let id: String
	let name: String
	let price: Double
	let prevClose: Double
	let change: Double
	let changePct: Double
	let decimals: Int
	let updatedText: String

	var displayPrice: String {
		String(format: "%.\(decimals)f", locale: Locale(identifier: "en_US_POSIX"), price)
	}

	var displayPct: String {
		String(format: "%@%.2f%%", locale: Locale(identifier: "en_US_POSIX"), changePct > 0.000001 ? "+" : "", changePct)
	}

	var line: String {
		"\(name)  \(displayPrice)  \(displayPct)"
	}

	var tone: NSColor? {
		if change > 0.000001 { return .systemRed }
		if change < -0.000001 { return .systemGreen }
		return nil
	}
}

private func marketOf(_ id: String) -> String {
	let lower = id.lowercased()
	for prefix in ["hk", "sh", "sz", "us"] where lower.hasPrefix(prefix) {
		return prefix
	}
	return ""
}

private func normalizeSymbol(_ raw: String) -> String? {
	let s = raw.trimmingCharacters(in: .whitespacesAndNewlines)
	if s.isEmpty { return nil }
	let lower = s.lowercased()
	if lower.range(of: "^(hk|sh|sz)\\d+$", options: .regularExpression) != nil {
		return lower
	}
	if lower.range(of: "^us[a-z0-9.]+$", options: .regularExpression) != nil {
		return "us" + s.dropFirst(2).uppercased()
	}
	if s.range(of: "^\\d+$", options: .regularExpression) != nil {
		if s.count == 5 { return "hk" + s }
		if s.count == 6 { return (s.hasPrefix("6") || s.hasPrefix("9") ? "sh" : "sz") + s }
		return nil
	}
	if lower.range(of: "^[a-z][a-z0-9.]*$", options: .regularExpression) != nil {
		return "us" + s.uppercased()
	}
	return nil
}

private func decodeWatchlist(_ data: Data) -> [String]? {
	guard let object = try? JSONSerialization.jsonObject(with: data) else { return nil }
	let raw: [Any]?
	if let array = object as? [Any] {
		raw = array
	} else if let dictionary = object as? [String: Any], let symbols = dictionary["symbols"] as? [Any] {
		raw = symbols
	} else {
		return nil
	}
	guard let items = raw else { return nil }
	var out: [String] = []
	var seen = Set<String>()
	for item in items {
		let text: String
		if let value = item as? String {
			text = value
		} else if let value = item as? NSNumber {
			text = value.stringValue
		} else {
			continue
		}
		guard let symbol = normalizeSymbol(text), !seen.contains(symbol) else { continue }
		seen.insert(symbol)
		out.append(symbol)
		if out.count >= 24 { break }
	}
	return out
}

private func decimalsFor(_ rawText: String, market: String) -> Int {
	guard let dot = rawText.firstIndex(of: ".") else {
		return market == "hk" ? 3 : 2
	}
	let digits = rawText.distance(from: rawText.index(after: dot), to: rawText.endIndex)
	return min(4, max(2, digits))
}

private func displayTime(_ raw: String) -> String {
	var s = raw.replacingOccurrences(of: "/", with: "-")
	if !s.contains("-"), s.count >= 14 {
		let c = Array(s)
		s = String(c[0..<4]) + "-" + String(c[4..<6]) + "-" + String(c[6..<8]) + " "
			+ String(c[8..<10]) + ":" + String(c[10..<12]) + ":" + String(c[12..<14])
	}
	let chars = Array(s)
	if chars.count >= 16, chars[4] == "-" {
		s = String(chars.dropFirst(5))
	}
	return s
}

private func value(_ qt: [Any], _ index: Int) -> Double? {
	guard index < qt.count else { return nil }
	if let number = qt[index] as? NSNumber { return number.doubleValue }
	if let text = qt[index] as? String { return Double(text) }
	return nil
}

private func textValue(_ qt: [Any], _ index: Int) -> String? {
	guard index < qt.count else { return nil }
	if let text = qt[index] as? String { return text }
	if let number = qt[index] as? NSNumber { return number.stringValue }
	return nil
}

private func parseQuote(id: String, data: Data) -> Quote? {
	guard
		let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
		let dataObject = root["data"] as? [String: Any],
		let node = dataObject[id] as? [String: Any],
		let qtObject = node["qt"] as? [String: Any],
		let qt = qtObject[id] as? [Any],
		qt.count >= 35
	else {
		return nil
	}
	let market = marketOf(id)
	let rawPrice = value(qt, 3) ?? 0
	let prevClose = value(qt, 4) ?? rawPrice
	let price = rawPrice > 0 ? rawPrice : prevClose
	if price <= 0 { return nil }
	let change = value(qt, 31) ?? (price - prevClose)
	let changePct = value(qt, 32) ?? (prevClose > 0 ? (price - prevClose) / prevClose * 100 : 0)
	let name = textValue(qt, 1) ?? id
	let time = displayTime(textValue(qt, 30) ?? "")
	let decimals = decimalsFor(textValue(qt, 3) ?? String(rawPrice), market: market)
	return Quote(
		id: id,
		name: name,
		price: price,
		prevClose: prevClose,
		change: change,
		changePct: changePct,
		decimals: decimals,
		updatedText: time
	)
}

private final class QuoteService {
	private let bases = [
		"https://ifzq.gtimg.cn",
		"https://proxy.finance.qq.com/ifzqgtimg",
	]
	private let session: URLSession

	init() {
		let configuration = URLSessionConfiguration.ephemeral
		configuration.timeoutIntervalForRequest = 8
		configuration.timeoutIntervalForResource = 10
		session = URLSession(configuration: configuration)
	}

	func fetch(id: String, completion: @escaping (Quote?, String?) -> Void) {
		let endpoint = marketOf(id) == "us" ? "usMinute" : "minute"

		func attempt(_ index: Int, lastError: String?) {
			guard index < bases.count else {
				completion(nil, lastError ?? "请求失败")
				return
			}
			guard let url = URL(string: "\(bases[index])/appstock/app/\(endpoint)/query?code=\(id)") else {
				attempt(index + 1, lastError: lastError ?? "无效地址")
				return
			}
			var request = URLRequest(url: url)
			request.timeoutInterval = 8
			request.setValue("Mozilla/5.0 (Macintosh; Intel Mac OS X) QuoteWatchMenuBar", forHTTPHeaderField: "User-Agent")
			request.setValue("https://gu.qq.com/", forHTTPHeaderField: "Referer")

			session.dataTask(with: request) { [weak self] data, response, error in
				var failure: String?
				if let error = error {
					failure = "请求失败: \(error.localizedDescription)"
				} else if let http = response as? HTTPURLResponse, http.statusCode != 200 {
					failure = "HTTP \(http.statusCode)"
				} else if let data = data, let quote = self?.parse(id: id, data: data) {
					completion(quote, nil)
					return
				} else {
					failure = "暂无行情数据"
				}
				attempt(index + 1, lastError: failure)
			}.resume()
		}

		attempt(0, lastError: nil)
	}

	private func parse(id: String, data: Data) -> Quote? {
		parseQuote(id: id, data: data)
	}
}

private func marketPhase(for id: String, now: Date = Date()) -> MarketPhase {
	let market = marketOf(id)
	let zoneName: String
	switch market {
	case "us":
		zoneName = "America/New_York"
	case "hk", "sh", "sz":
		zoneName = "Asia/Hong_Kong"
	default:
		return .closed
	}
	guard let zone = TimeZone(identifier: zoneName) else { return .closed }
	var calendar = Calendar(identifier: .gregorian)
	calendar.timeZone = zone
	let weekday = calendar.component(.weekday, from: now)
	if weekday == 1 || weekday == 7 { return .closed }
	let minutes = calendar.component(.hour, from: now) * 60 + calendar.component(.minute, from: now)
	switch market {
	case "hk":
		if minutes >= 540, minutes < 570 { return .auction }
		if (minutes >= 570 && minutes < 720) || (minutes >= 780 && minutes < 960) { return .open }
	case "sh", "sz":
		if minutes >= 555, minutes < 570 { return .auction }
		if (minutes >= 570 && minutes < 690) || (minutes >= 780 && minutes < 900) { return .open }
	case "us":
		if minutes >= 570, minutes < 960 { return .open }
	default:
		break
	}
	return .closed
}

final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate {
	private let watchlistURL = FileManager.default.homeDirectoryForCurrentUser
		.appendingPathComponent("Library/Application Support/Tern/plugin-data/quote-watch/watchlist.json")
	private let kvURL = FileManager.default.homeDirectoryForCurrentUser
		.appendingPathComponent("Library/Application Support/Tern/plugin-data/quote-watch/kv.json")

	private let service = QuoteService()
	private var statusItem: NSStatusItem?
	private var timer: Timer?
	private var isFetching = false
	private var pendingRefresh = false
	private var order: [String] = []
	private var quotes: [String: Quote] = [:]
	private var errors: [String: String] = [:]
	private var primary = ""
	private var statusText = "休市 · 每 30 秒刷新"
	private var intervalSeconds = 30
	private var loadError: String?
	private var isMenuOpen = false
	private var needsMenuRebuild = false

	private var primaryQuote: Quote? {
		if let quote = quotes[primary] { return quote }
		for id in order {
			if let quote = quotes[id] { return quote }
		}
		return nil
	}

	func applicationDidFinishLaunching(_ notification: Notification) {
		NSApp.setActivationPolicy(.accessory)
		let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
		if let button = item.button {
			button.title = "行情…"
			button.toolTip = "自选行情"
		}
		statusItem = item
		rebuildMenu()
		updateStatusItem()
		poll()
	}

	func applicationWillTerminate(_ notification: Notification) {
		timer?.invalidate()
	}

	private func loadWatchlistAndPrimary() {
		loadError = nil
		let fileManager = FileManager.default
		if fileManager.fileExists(atPath: watchlistURL.path) {
			do {
				let data = try Data(contentsOf: watchlistURL)
				if let list = decodeWatchlist(data) {
					order = list
				} else {
					loadError = "自选文件解析失败"
				}
			} catch {
				loadError = "读取自选文件失败"
			}
		} else {
			order = []
			loadError = "未找到自选文件"
		}

		var kvPrimary: String?
		if let data = try? Data(contentsOf: kvURL),
			let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
			let text = object["primary"] as? String {
			kvPrimary = text
		}
		if let candidate = kvPrimary, order.contains(candidate) {
			primary = candidate
		} else if !order.contains(primary) {
			primary = order.first ?? ""
		}

		let allowed = Set(order)
		quotes = quotes.filter { allowed.contains($0.key) }
		errors = errors.filter { allowed.contains($0.key) }
	}

	private func computeStatus() {
		let phases = order.map { marketPhase(for: $0) }
		if phases.contains(.open) {
			statusText = "交易中 · 每 5 秒刷新"
			intervalSeconds = 5
		} else if phases.contains(.auction) {
			statusText = "集合竞价 · 每 5 秒刷新"
			intervalSeconds = 5
		} else {
			statusText = "休市 · 每 30 秒刷新"
			intervalSeconds = 30
		}
	}

	private func poll() {
		if isFetching {
			pendingRefresh = true
			return
		}
		loadWatchlistAndPrimary()
		computeStatus()
		rebuildMenu()
		updateStatusItem()
		guard !order.isEmpty else {
			scheduleNext()
			return
		}

		isFetching = true
		let ids = order
		let lock = NSLock()
		var results: [String: (Quote?, String?)] = [:]
		let group = DispatchGroup()
		for id in ids {
			group.enter()
			service.fetch(id: id) { quote, error in
				lock.lock()
				results[id] = (quote, error)
				lock.unlock()
				group.leave()
			}
		}
		group.notify(queue: .main) { [weak self] in
			guard let self = self else { return }
			self.isFetching = false
			for id in ids {
				guard let (quote, error) = results[id] else { continue }
				if let quote = quote {
					self.quotes[id] = quote
					self.errors[id] = nil
				} else if let error = error {
					self.errors[id] = error
				}
			}
			let allowed = Set(self.order)
			self.quotes = self.quotes.filter { allowed.contains($0.key) }
			self.errors = self.errors.filter { allowed.contains($0.key) }
			self.computeStatus()
			self.rebuildMenu()
			self.updateStatusItem()
			if self.pendingRefresh {
				self.pendingRefresh = false
				self.poll()
			} else {
				self.scheduleNext()
			}
		}
	}

	private func scheduleNext() {
		timer?.invalidate()
		let next = Timer(timeInterval: TimeInterval(intervalSeconds), repeats: false) { [weak self] _ in
			self?.poll()
		}
		RunLoop.main.add(next, forMode: .common)
		timer = next
	}

	private func menuBarFont() -> NSFont {
		NSFont.menuBarFont(ofSize: 0)
	}

	private func updateStatusItem() {
		guard let button = statusItem?.button else { return }
		if let quote = primaryQuote {
			let text = "\(quote.name) \(quote.displayPrice) \(quote.displayPct)"
			if let tone = quote.tone {
				button.attributedTitle = NSAttributedString(string: text, attributes: [
					.font: menuBarFont(),
					.foregroundColor: tone,
				])
			} else {
				button.title = text
			}
			button.toolTip = "\(quote.line) · 更新 \(quote.updatedText)"
		} else if let err = loadError {
			button.title = "行情—"
			button.toolTip = err
		} else if let id = order.first, let err = errors[id] {
			button.title = "行情—"
			button.toolTip = "\(id): \(err)"
		} else {
			button.title = "行情…"
			button.toolTip = "自选行情"
		}
	}

	private func rebuildMenu() {
		if isMenuOpen {
			needsMenuRebuild = true
			return
		}
		needsMenuRebuild = false
		let menu = NSMenu()
		menu.delegate = self
		menu.autoenablesItems = false

		if let loadError = loadError {
			let item = NSMenuItem(title: "自选文件：\(loadError)", action: nil, keyEquivalent: "")
			item.isEnabled = false
			menu.addItem(item)
		}

		if order.isEmpty && loadError == nil {
			let item = NSMenuItem(title: "自选列表为空", action: nil, keyEquivalent: "")
			item.isEnabled = false
			menu.addItem(item)
		}

		for id in order {
			if let quote = quotes[id] {
				let item = NSMenuItem(title: quote.line, action: #selector(copyQuote(_:)), keyEquivalent: "")
				item.target = self
				item.representedObject = quote.line
				var tooltip = "\(id) · 更新 \(quote.updatedText) · 点击复制"
				if let error = errors[id] {
					tooltip += " · 本次刷新失败: \(error)"
				}
				item.toolTip = tooltip
				if id == primary {
					item.title = "● \(quote.line)"
				}
				menu.addItem(item)
			} else if let error = errors[id] {
				let item = NSMenuItem(title: "\(id)  获取失败", action: nil, keyEquivalent: "")
				item.isEnabled = false
				item.toolTip = error
				menu.addItem(item)
			} else {
				let item = NSMenuItem(title: "\(id)  加载中…", action: nil, keyEquivalent: "")
				item.isEnabled = false
				menu.addItem(item)
			}
		}

		if !order.isEmpty {
			menu.addItem(.separator())
			let status = NSMenuItem(title: statusText, action: nil, keyEquivalent: "")
			status.isEnabled = false
			menu.addItem(status)
		}

		menu.addItem(.separator())
		let refresh = NSMenuItem(title: "刷新", action: #selector(refreshNow), keyEquivalent: "r")
		refresh.target = self
		menu.addItem(refresh)

		let reveal = NSMenuItem(title: "在 Finder 显示自选文件", action: #selector(revealWatchlist), keyEquivalent: "")
		reveal.target = self
		menu.addItem(reveal)

		menu.addItem(.separator())
		let quit = NSMenuItem(title: "退出", action: #selector(quitApp), keyEquivalent: "q")
		quit.target = self
		menu.addItem(quit)

		statusItem?.menu = menu
	}

	func menuWillOpen(_ menu: NSMenu) {
		isMenuOpen = true
	}

	func menuDidClose(_ menu: NSMenu) {
		isMenuOpen = false
		if needsMenuRebuild {
			rebuildMenu()
		}
	}

	@objc private func copyQuote(_ sender: NSMenuItem) {
		guard let text = sender.representedObject as? String else { return }
		let pasteboard = NSPasteboard.general
		pasteboard.clearContents()
		pasteboard.setString(text, forType: .string)
	}

	@objc private func refreshNow() {
		poll()
	}

	@objc private func revealWatchlist() {
		if FileManager.default.fileExists(atPath: watchlistURL.path) {
			NSWorkspace.shared.activateFileViewerSelecting([watchlistURL])
		} else {
			let directory = watchlistURL.deletingLastPathComponent()
			if FileManager.default.fileExists(atPath: directory.path) {
				NSWorkspace.shared.open(directory)
			}
		}
	}

	@objc private func quitApp() {
		NSApp.terminate(nil)
	}
}

let application = NSApplication.shared
let delegate = AppDelegate()
application.delegate = delegate
application.run()
