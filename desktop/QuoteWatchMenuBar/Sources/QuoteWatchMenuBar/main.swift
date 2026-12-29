import AppKit
import Foundation

private let maxWatchlistCount = 24

// High-contrast palette sampled from the reference dashboard: red #F2495C, green #73BF69.
private let upTone = NSColor(srgbRed: 242.0 / 255.0, green: 73.0 / 255.0, blue: 92.0 / 255.0, alpha: 1)
private let downTone = NSColor(srgbRed: 115.0 / 255.0, green: 191.0 / 255.0, blue: 105.0 / 255.0, alpha: 1)
private let midGrayTone = NSColor(srgbRed: 0.62, green: 0.62, blue: 0.64, alpha: 1)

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
	let spark: [Double]
	let openPrice: Double?
	let highPrice: Double?
	let lowPrice: Double?

	var displayPrice: String {
		compact(price)
	}

	var displayPct: String {
		if changePct > 0.000001 {
			return String(format: "+ %.2f%%", locale: Locale(identifier: "en_US_POSIX"), changePct)
		}
		if changePct < -0.000001 {
			return String(format: "- %.2f%%", locale: Locale(identifier: "en_US_POSIX"), abs(changePct))
		}
		return "0.00%"
	}

	var line: String {
		"\(name)  \(displayPrice)  \(displayPct)"
	}

	private func compact(_ value: Double) -> String {
		var text = String(format: "%.\(decimals)f", locale: Locale(identifier: "en_US_POSIX"), value)
		if text.contains(".") {
			while text.hasSuffix("0") { text.removeLast() }
			if text.hasSuffix(".") { text.removeLast() }
		}
		return text
	}

	private func formattedPrice(_ value: Double?) -> String {
		guard let value = value, value > 0 else { return "—" }
		return compact(value)
	}

	var displayLow: String { formattedPrice(lowPrice) }
	var displayOpen: String { formattedPrice(openPrice) }
	var displayHigh: String { formattedPrice(highPrice) }

	var menuBarText: String {
		"\(name) \(displayPrice) \(displayPct)  [\(displayLow) \(displayOpen) \(displayHigh)]"
	}

	var tone: NSColor? {
		if change > 0.000001 { return upTone }
		if change < -0.000001 { return downTone }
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
	if lower.range(of: "^hk[a-z][a-z0-9.]*$", options: .regularExpression) != nil {
		return "hk" + s.dropFirst(2).uppercased()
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
		if out.count >= maxWatchlistCount { break }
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

private func parseSparkline(node: [String: Any], prevClose: Double, price: Double) -> [Double] {
	var points: [Double] = []
	if
		let inner = node["data"] as? [String: Any],
		let rows = inner["data"] as? [Any]
	{
		points.reserveCapacity(rows.count)
		for row in rows {
			guard let text = row as? String else { continue }
			let fields = text.split(whereSeparator: { $0 == " " || $0 == "\t" })
			guard fields.count >= 2, let value = Double(fields[1]), value > 0 else { continue }
			points.append(value)
		}
	}
	if points.count >= 2 {
		return points
	}
	if prevClose > 0, price > 0 {
		return [prevClose, price]
	}
	return points
}

private func sparklineImage(spark: [Double], prevClose: Double, tone: NSColor) -> NSImage? {
	guard !spark.isEmpty else { return nil }
	let width: CGFloat = 34
	let height: CGFloat = 14
	let image = NSImage(size: NSSize(width: width, height: height), flipped: false, drawingHandler: { _ in
		var points = spark
		if points.count > 64 {
			let lastIndex = points.count - 1
			points = (0..<64).map { index in
				let raw = Double(index) * Double(lastIndex) / 63.0
				return spark[Int(raw.rounded())]
			}
		}
		var low = points.min() ?? 0
		var high = points.max() ?? 0
		if prevClose > 0 {
			low = min(low, prevClose)
			high = max(high, prevClose)
		}
		if high - low < 0.000001 {
			let padding = max(abs(high) * 0.005, 0.01)
			low -= padding
			high += padding
		}
		let insetX: CGFloat = 1.5
		let insetY: CGFloat = 2
		let plotWidth = width - insetX * 2
		let plotHeight = height - insetY * 2
		let span = high - low

		func point(at index: Int, count: Int) -> NSPoint {
			let x = count <= 1
				? insetX + plotWidth / 2
				: insetX + CGFloat(index) * plotWidth / CGFloat(count - 1)
			let ratio = CGFloat((points[index] - low) / span)
			let y = insetY + ratio * plotHeight
			return NSPoint(x: x, y: y)
		}

		let line = NSBezierPath()
		let count = points.count
		line.move(to: point(at: 0, count: count))
		for index in 1..<max(1, count) {
			line.line(to: point(at: index, count: count))
		}
		line.lineWidth = 1.4
		line.lineJoinStyle = .round
		line.lineCapStyle = .round

		if count >= 2 {
			let fill = NSBezierPath()
			fill.move(to: NSPoint(x: insetX, y: 0))
			for index in 0..<count {
				fill.line(to: point(at: index, count: count))
			}
			fill.line(to: NSPoint(x: width - insetX, y: 0))
			fill.close()
			tone.withAlphaComponent(0.16).setFill()
			fill.fill()
		}

		tone.setStroke()
		line.stroke()

		let endPoint = point(at: count - 1, count: count)
		let dot = NSBezierPath(ovalIn: NSRect(x: endPoint.x - 1.3, y: endPoint.y - 1.3, width: 2.6, height: 2.6))
		tone.setFill()
		dot.fill()
		return true
	})
	image.isTemplate = false
	return image
}

private func menuBarAttributedTitle(for quote: Quote, font: NSFont) -> NSAttributedString {
	let result = NSMutableAttributedString()
	func append(_ text: String, _ color: NSColor) {
		result.append(NSAttributedString(string: text, attributes: [
			.font: font,
			.foregroundColor: color,
		]))
	}
	append("\(quote.name) \(quote.displayPrice) \(quote.displayPct)", quote.tone ?? .labelColor)
	append("  [", midGrayTone)
	append(quote.displayLow, quote.lowPrice == nil ? midGrayTone : downTone)
	append(" ", midGrayTone)
	append(quote.displayOpen, midGrayTone)
	append(" ", midGrayTone)
	append(quote.displayHigh, quote.highPrice == nil ? midGrayTone : upTone)
	append("]", midGrayTone)
	return result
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
	let spark = parseSparkline(node: node, prevClose: prevClose, price: price)
	let openPrice = value(qt, 5).flatMap { $0 > 0 ? $0 : nil }
	let highPrice = value(qt, 33).flatMap { $0 > 0 ? $0 : nil }
	let lowPrice = value(qt, 34).flatMap { $0 > 0 ? $0 : nil }
	return Quote(
		id: id,
		name: name,
		price: price,
		prevClose: prevClose,
		change: change,
		changePct: changePct,
		decimals: decimals,
		updatedText: time,
		spark: spark,
		openPrice: openPrice,
		highPrice: highPrice,
		lowPrice: lowPrice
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

	func search(query: String, completion: @escaping ([SymbolResult]?, String?) -> Void) {
		var components = URLComponents(string: "https://smartbox.gtimg.cn/s3/")
		components?.queryItems = [
			URLQueryItem(name: "q", value: query),
			URLQueryItem(name: "t", value: "all"),
		]
		guard let url = components?.url else {
			completion(nil, "无效搜索地址")
			return
		}
		var request = URLRequest(url: url)
		request.timeoutInterval = 8
		request.setValue("Mozilla/5.0 (Macintosh; Intel Mac OS X) QuoteWatchMenuBar", forHTTPHeaderField: "User-Agent")
		session.dataTask(with: request) { data, response, error in
			if let error = error {
				completion(nil, "搜索失败: \(error.localizedDescription)")
				return
			}
			if let http = response as? HTTPURLResponse, http.statusCode != 200 {
				completion(nil, "搜索失败: HTTP \(http.statusCode)")
				return
			}
			guard let data = data else {
				completion(nil, "搜索失败：空响应")
				return
			}
			completion(parseSmartbox(data), nil)
		}.resume()
	}

	private func parse(id: String, data: Data) -> Quote? {
		parseQuote(id: id, data: data)
	}
}

private struct SymbolResult {
	let id: String
	let code: String
	let name: String
	let marketTag: String
}

private func decodeSmartboxText(_ raw: String) -> String {
	guard let data = "\"\(raw)\"".data(using: .utf8),
		let decoded = try? JSONDecoder().decode(String.self, from: data)
	else {
		return raw
	}
	return decoded
}

private func parseSmartbox(_ data: Data) -> [SymbolResult] {
	guard
		let text = String(data: data, encoding: .utf8),
		let first = text.firstIndex(of: "\""),
		let last = text.lastIndex(of: "\""),
		first < last
	else {
		return []
	}
	let payload = text[text.index(after: first)..<last]
	var results: [SymbolResult] = []
	var seen = Set<String>()
	for chunk in payload.split(separator: "^", omittingEmptySubsequences: true) {
		let fields = chunk.split(separator: "~", omittingEmptySubsequences: false).map(String.init)
		guard fields.count >= 5 else { continue }
		let market = fields[0].lowercased()
		let secType = fields[4].uppercased()
		let isIndex = secType.hasPrefix("ZS")
		guard ["hk", "sh", "sz", "us"].contains(market), secType.hasPrefix("GP") || isIndex else { continue }
		let upperCode = fields[1].uppercased()
		let id: String
		let displayCode: String
		if market == "us" {
			let base = upperCode.split(separator: ".").first.map(String.init) ?? upperCode
			id = "us" + base
			displayCode = base
		} else {
			id = market + upperCode
			displayCode = upperCode
		}
		guard normalizeSymbol(id) != nil, !seen.contains(id) else { continue }
		seen.insert(id)
		let name = decodeSmartboxText(fields[2])
		let baseTag: String
		switch market {
		case "hk": baseTag = "港股"
		case "us": baseTag = "美股"
		default: baseTag = "A股"
		}
		let tag = isIndex ? "\(baseTag)指数" : baseTag
		results.append(SymbolResult(id: id, code: displayCode, name: name, marketTag: tag))
		if results.count >= 8 { break }
	}
	return results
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
	private var statusItems: [String: NSStatusItem] = [:]
	private var statusOrder: [String] = []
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
	private var needsPresentationRefresh = false

	func applicationDidFinishLaunching(_ notification: Notification) {
		NSApp.setActivationPolicy(.accessory)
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
		refreshPresentation()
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
			self.refreshPresentation()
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

	private func refreshPresentation() {
		if isMenuOpen {
			needsPresentationRefresh = true
			return
		}
		needsPresentationRefresh = false
		syncStatusItems()
		updateStatusItems()
		rebuildMenus()
	}

	private func syncStatusItems() {
		let desired = order.isEmpty ? [""] : order
		guard desired != statusOrder else { return }
		for item in statusItems.values {
			NSStatusBar.system.removeStatusItem(item)
		}
		statusItems.removeAll()
		statusOrder = desired
		// NSStatusBar inserts each new item to the left of existing ones.
		for id in desired.reversed() {
			statusItems[id] = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
		}
	}

	private func updateStatusItems() {
		for id in statusOrder {
			guard let button = statusItems[id]?.button else { continue }
			if id.isEmpty {
				button.image = nil
				if let err = loadError {
					button.title = "行情—"
					button.toolTip = err
				} else {
					button.title = "行情…"
					button.toolTip = "自选行情"
				}
				continue
			}
			if let quote = quotes[id] {
				button.attributedTitle = menuBarAttributedTitle(for: quote, font: menuBarFont())
				if let image = sparklineImage(spark: quote.spark, prevClose: quote.prevClose, tone: quote.tone ?? .secondaryLabelColor) {
					button.image = image
					button.imagePosition = .imageRight
					button.imageScaling = .scaleNone
				} else {
					button.image = nil
				}
				var tooltip = "\(quote.line) · 更新 \(quote.updatedText)"
				if let err = errors[id] {
					tooltip += " · 本次刷新失败: \(err)"
				}
				button.toolTip = tooltip
			} else if let err = errors[id] {
				button.image = nil
				button.title = "\(id) 行情—"
				button.toolTip = err
			} else {
				button.image = nil
				button.title = "\(id) 行情…"
				button.toolTip = "\(id) 加载中"
			}
		}
	}

	private func rebuildMenus() {
		for item in statusItems.values {
			item.menu = makeMenu()
		}
	}

	private func makeMenu() -> NSMenu {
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

		let subscribe = NSMenuItem(title: "订阅行情…", action: #selector(subscribeSymbol), keyEquivalent: "")
		subscribe.target = self
		menu.addItem(subscribe)

		let manage = NSMenuItem(title: "管理订阅…", action: #selector(manageSubscriptions), keyEquivalent: "")
		manage.target = self
		menu.addItem(manage)

		let reveal = NSMenuItem(title: "在 Finder 显示自选文件", action: #selector(revealWatchlist), keyEquivalent: "")
		reveal.target = self
		menu.addItem(reveal)

		menu.addItem(.separator())
		let quit = NSMenuItem(title: "退出", action: #selector(quitApp), keyEquivalent: "q")
		quit.target = self
		menu.addItem(quit)
		return menu
	}

	func menuWillOpen(_ menu: NSMenu) {
		isMenuOpen = true
	}

	func menuDidClose(_ menu: NSMenu) {
		isMenuOpen = false
		if needsPresentationRefresh {
			needsPresentationRefresh = false
			DispatchQueue.main.async { [weak self] in
				self?.refreshPresentation()
			}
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

	private func writeWatchlist(_ ids: [String]) -> Bool {
		do {
			let directory = watchlistURL.deletingLastPathComponent()
			try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
			let text = "[" + ids.map { "\"\($0)\"" }.joined(separator: ", ") + "]\n"
			try text.write(to: watchlistURL, atomically: true, encoding: .utf8)
			return true
		} catch {
			showAlert("保存自选文件失败", error.localizedDescription)
			return false
		}
	}

	private func activateForAlert() {
		NSApp.activate(ignoringOtherApps: true)
	}

	private func showAlert(_ title: String, _ message: String = "") {
		activateForAlert()
		let alert = NSAlert()
		alert.messageText = title
		alert.informativeText = message
		alert.addButton(withTitle: "好")
		alert.runModal()
	}

	private func addSubscription(_ id: String) {
		loadWatchlistAndPrimary()
		if let loadError = loadError, FileManager.default.fileExists(atPath: watchlistURL.path) {
			showAlert("无法修改自选文件", loadError)
			return
		}
		if order.contains(id) {
			let name = quotes[id]?.name ?? id
			showAlert("已在自选中", "\(name)（\(id)）已经订阅")
			return
		}
		if order.count >= maxWatchlistCount {
			showAlert("自选已满", "最多订阅 \(maxWatchlistCount) 个行情")
			return
		}
		var updated = order
		updated.append(id)
		guard writeWatchlist(updated) else { return }
		loadWatchlistAndPrimary()
		computeStatus()
		refreshPresentation()
		poll()
	}

	private func removeSubscription(_ id: String) {
		loadWatchlistAndPrimary()
		if let loadError = loadError {
			showAlert("无法修改自选文件", loadError)
			return
		}
		var updated = order
		let before = updated.count
		updated.removeAll { $0 == id }
		guard updated.count != before else { return }
		guard writeWatchlist(updated) else { return }
		loadWatchlistAndPrimary()
		computeStatus()
		refreshPresentation()
		poll()
	}

	private func pickSearchResult(_ results: [SymbolResult]) {
		activateForAlert()
		let alert = NSAlert()
		alert.messageText = "选择要订阅的行情"
		alert.informativeText = "找到 \(results.count) 个匹配结果"
		alert.addButton(withTitle: "订阅")
		alert.addButton(withTitle: "取消")
		let popup = NSPopUpButton(frame: NSRect(x: 0, y: 0, width: 320, height: 26), pullsDown: false)
		popup.addItems(withTitles: results.map { "\($0.name)  \($0.marketTag) \($0.code)" })
		alert.accessoryView = popup
		alert.window.initialFirstResponder = popup
		guard alert.runModal() == .alertFirstButtonReturn else { return }
		let index = popup.indexOfSelectedItem
		guard index >= 0, index < results.count else { return }
		addSubscription(results[index].id)
	}

	@objc private func subscribeSymbol() {
		activateForAlert()
		let alert = NSAlert()
		alert.messageText = "订阅行情"
		alert.informativeText = "输入股票或指数代码/名称（如 sh600519、hk00700、usNVDA、sh000001、上证指数、创业板指）"
		alert.addButton(withTitle: "订阅")
		alert.addButton(withTitle: "取消")
		let input = NSTextField(frame: NSRect(x: 0, y: 0, width: 300, height: 24))
		input.placeholderString = "代码或名称"
		alert.accessoryView = input
		alert.window.initialFirstResponder = input
		guard alert.runModal() == .alertFirstButtonReturn else { return }
		let raw = input.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
		guard !raw.isEmpty else { return }
		if let id = normalizeSymbol(raw) {
			addSubscription(id)
			return
		}
		service.search(query: raw) { [weak self] results, error in
			DispatchQueue.main.async {
				guard let self = self else { return }
				if let error = error {
					self.showAlert("搜索失败", error)
					return
				}
				guard let results = results, !results.isEmpty else {
					self.showAlert("未找到匹配的行情", "没有找到与“\(raw)”匹配的股票")
					return
				}
				if results.count == 1 {
					self.addSubscription(results[0].id)
				} else {
					self.pickSearchResult(results)
				}
			}
		}
	}

	@objc private func manageSubscriptions() {
		while true {
			loadWatchlistAndPrimary()
			guard !order.isEmpty else {
				showAlert("暂无订阅", "先使用“订阅行情…”添加行情")
				return
			}
			activateForAlert()
			let alert = NSAlert()
			alert.messageText = "管理订阅"
			alert.informativeText = "选择要取消订阅的行情（共 \(order.count) 个）"
			alert.addButton(withTitle: "完成")
			alert.addButton(withTitle: "取消订阅")
			let popup = NSPopUpButton(frame: NSRect(x: 0, y: 0, width: 300, height: 26), pullsDown: false)
			popup.addItems(withTitles: order.map { id in
				if let quote = quotes[id] { return "\(quote.name)  \(id)" }
				return id
			})
			alert.accessoryView = popup
			alert.window.initialFirstResponder = popup
			let response = alert.runModal()
			guard response == .alertSecondButtonReturn else { return }
			let index = popup.indexOfSelectedItem
			guard index >= 0, index < order.count else { return }
			removeSubscription(order[index])
			if order.isEmpty { return }
		}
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
