import AppKit
import Combine
import CoreFoundation
import Foundation
import Security
import SwiftUI
import UniformTypeIdentifiers
import WebKit

enum MailMIME {
    private struct BodyCandidates {
        var plainText: [String] = []
        var htmlText: [String] = []
        var htmlBody: [String] = []

        mutating func append(_ other: BodyCandidates) {
            plainText.append(contentsOf: other.plainText)
            htmlText.append(contentsOf: other.htmlText)
            htmlBody.append(contentsOf: other.htmlBody)
        }
    }

    static func headers(from headerText: String) -> [String: String] {
        var unfolded: [String] = []
        for line in headerText.replacingOccurrences(of: "\r\n", with: "\n").split(separator: "\n", omittingEmptySubsequences: false) {
            if let first = line.unicodeScalars.first, CharacterSet.whitespaces.contains(first), !unfolded.isEmpty {
                unfolded[unfolded.count - 1] += " " + line.trimmingCharacters(in: .whitespaces)
            } else {
                unfolded.append(String(line))
            }
        }

        var result: [String: String] = [:]
        for line in unfolded {
            guard let colon = line.firstIndex(of: ":") else {
                continue
            }
            let name = String(line[..<colon]).trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            let value = String(line[line.index(after: colon)...]).trimmingCharacters(in: .whitespacesAndNewlines)
            if !name.isEmpty {
                result[name] = value
            }
        }
        return result
    }

    static func decodeHeaderValue(_ value: String) -> String {
        let pattern = #"=\?([^?]+)\?([bBqQ])\?([^?]*)\?="#
        guard let regex = try? NSRegularExpression(pattern: pattern) else {
            return value
        }
        let nsValue = value as NSString
        let matches = regex.matches(in: value, range: NSRange(location: 0, length: nsValue.length))
        guard !matches.isEmpty else {
            return value
        }

        var output = ""
        var cursor = 0
        for match in matches {
            output += nsValue.substring(with: NSRange(location: cursor, length: match.range.location - cursor))
            let charset = nsValue.substring(with: match.range(at: 1))
            let encoding = nsValue.substring(with: match.range(at: 2)).uppercased()
            let payload = nsValue.substring(with: match.range(at: 3))
            let data: Data?
            if encoding == "B" {
                data = Data(base64Encoded: payload)
            } else {
                data = decodeQuotedPrintable(Data(payload.replacingOccurrences(of: "_", with: " ").utf8))
            }
            if let data {
                output += string(from: data, charset: charset)
            }
            cursor = match.range.location + match.range.length
        }
        output += nsValue.substring(from: cursor)
        return output.replacingOccurrences(of: "  ", with: " ").trimmingCharacters(in: .whitespacesAndNewlines)
    }

    static func messageContent(headerText: String, bodyData: Data, allowRemoteImages: Bool) -> (text: String, html: String) {
        let messageHeaders = headers(from: headerText)
        let candidates = bodyCandidates(
            headers: messageHeaders,
            bodyData: bodyData,
            depth: 0,
            allowRemoteImages: allowRemoteImages
        )
        let plainText = joinedBodyText(candidates.plainText)
        let htmlText = joinedBodyText(candidates.htmlText)
        return (
            plainText.isEmpty ? htmlText : plainText,
            candidates.htmlBody.first ?? ""
        )
    }

    static func splitRawMessage(_ data: Data) -> (headerData: Data, body: Data) {
        let split = splitHeadersAndBody(data)
        return (
            split.headers.data(using: .isoLatin1) ?? Data(split.headers.utf8),
            split.body
        )
    }

    static func plainText(fromHTML value: String) -> String {
        stripHTML(value)
    }

    static func sanitizedHTML(_ value: String, allowRemoteImages: Bool = false) -> String {
        let safeStyles = safeStyleBlocks(from: value)
        var html = value
            .replacingOccurrences(of: "(?is)<!--.*?(?:-->|$)", with: " ", options: .regularExpression)
            .replacingOccurrences(of: "(?is)<script\\b[^>]*>.*?(?:</script>|$)", with: " ", options: .regularExpression)
            .replacingOccurrences(of: "(?is)<iframe\\b[^>]*>.*?(?:</iframe>|$)", with: " ", options: .regularExpression)
            .replacingOccurrences(of: "(?is)<object\\b[^>]*>.*?(?:</object>|$)", with: " ", options: .regularExpression)
            .replacingOccurrences(of: "(?is)<style\\b[^>]*>.*?(?:</style>|$)", with: " ", options: .regularExpression)
            .replacingOccurrences(of: "(?is)<head\\b[^>]*>.*?(?:</head>|$)", with: " ", options: .regularExpression)
            .replacingOccurrences(of: "(?is)<(?:embed|base|link|meta)\\b[^>]*>", with: " ", options: .regularExpression)
            .replacingOccurrences(of: "(?is)</?form\\b[^>]*>", with: " ", options: .regularExpression)
            .replacingOccurrences(of: "(?is)<input\\b[^>]*>", with: " ", options: .regularExpression)
            .replacingOccurrences(of: "(?is)<(?:button|textarea|select|option)\\b[^>]*>.*?</(?:button|textarea|select|option)>", with: " ", options: .regularExpression)
            .replacingOccurrences(of: "(?is)\\s+on[a-z]+\\s*=\\s*(?:\"[^\"]*\"|'[^']*'|[^\\s>]+)", with: "", options: .regularExpression)
            .replacingOccurrences(of: "(?is)\\s+src\\s*=\\s*\"\\s*cid:[^\"]*\"", with: "", options: .regularExpression)
            .replacingOccurrences(of: "(?is)\\s+src\\s*=\\s*'\\s*cid:[^']*'", with: "", options: .regularExpression)
            .replacingOccurrences(of: "(?is)\\s+src\\s*=\\s*cid:[^\\s>]+", with: "", options: .regularExpression)
            .replacingOccurrences(of: "(?is)url\\(\\s*\"\\s*(?:https?:)?//[^\"]*\"\\s*\\)", with: "none", options: .regularExpression)
            .replacingOccurrences(of: "(?is)url\\(\\s*'\\s*(?:https?:)?//[^']*'\\s*\\)", with: "none", options: .regularExpression)
            .replacingOccurrences(of: "(?is)url\\(\\s*(?:https?:)?//[^\\s)]+\\s*\\)", with: "none", options: .regularExpression)
            .replacingOccurrences(of: "(?is)href\\s*=\\s*\"\\s*(?:javascript|data):[^\"]*\"", with: "href=\"#\"", options: .regularExpression)
            .replacingOccurrences(of: "(?is)href\\s*=\\s*'\\s*(?:javascript|data):[^']*'", with: "href=\"#\"", options: .regularExpression)
            .replacingOccurrences(of: "(?is)href\\s*=\\s*(?:javascript|data):[^\\s>]+", with: "href=\"#\"", options: .regularExpression)
            .replacingOccurrences(of: "(?is)<!doctype[^>]*>", with: "", options: .regularExpression)
            .replacingOccurrences(of: "(?is)</?(?:html|head|body)\\b[^>]*>", with: "", options: .regularExpression)
        if !allowRemoteImages {
            html = html
                .replacingOccurrences(of: "(?is)\\s+(?:src|srcset|background)\\s*=\\s*\"\\s*(?:https?:)?//[^\"]*\"", with: "", options: .regularExpression)
                .replacingOccurrences(of: "(?is)\\s+(?:src|srcset|background)\\s*=\\s*'\\s*(?:https?:)?//[^']*'", with: "", options: .regularExpression)
                .replacingOccurrences(of: "(?is)\\s+(?:src|background)\\s*=\\s*(?:https?:)?//[^\\s>]+", with: "", options: .regularExpression)
                .replacingOccurrences(of: "(?is)<img\\b(?!(?=[^>]*\\bsrc\\s*=))[^>]*>", with: "", options: .regularExpression)
                .replacingOccurrences(of: "(?is)<img\\b[^>]*\\bsrc\\s*=\\s*(?:\"\\s*\"|'\\s*'|\\s)[^>]*>", with: "", options: .regularExpression)
        }
        html = html.trimmingCharacters(in: .whitespacesAndNewlines)
        if safeStyles.isEmpty {
            return html
        }
        return "<style>\(safeStyles)</style>\n\(html)"
    }

    static func compactText(_ value: String, limit: Int) -> String {
        let normalized = decodeHTMLEntities(value)
            .replacingOccurrences(of: "\u{00a0}", with: " ")
            .split(whereSeparator: { $0.isWhitespace })
            .joined(separator: " ")
        if normalized.count <= limit {
            return normalized
        }
        return String(normalized.prefix(max(1, limit - 1))) + "…"
    }

    static func isoDate(responseText: String, headerDate: String?) -> String {
        if let date = internalDate(from: responseText) ?? mailDate(from: headerDate ?? "") {
            return ISO8601DateFormatter().string(from: date)
        }
        return ""
    }

    static func string(from data: Data, charset: String?) -> String {
        if let charset,
           let cfEncoding = CFStringConvertIANACharSetNameToEncoding(charset as CFString).nonInvalid,
           let decoded = String(data: data, encoding: String.Encoding(rawValue: CFStringConvertEncodingToNSStringEncoding(cfEncoding))) {
            return decoded
        }
        if let decoded = String(data: data, encoding: .utf8) {
            return decoded
        }
        if let decoded = String(data: data, encoding: .isoLatin1) {
            return decoded
        }
        return String(decoding: data, as: UTF8.self)
    }

    private static func decodeBody(_ data: Data, headers: [String: String]) -> String {
        let transfer = (headers["content-transfer-encoding"] ?? "").lowercased()
        let decodedData: Data
        if transfer == "base64" {
            let filtered = String(decoding: data, as: UTF8.self).filter { !$0.isWhitespace }
            decodedData = Data(base64Encoded: filtered) ?? data
        } else if transfer == "quoted-printable" {
            decodedData = decodeQuotedPrintable(data)
        } else {
            decodedData = data
        }
        return string(from: decodedData, charset: parameter("charset", in: headers["content-type"] ?? ""))
    }

    private static func bodyCandidates(
        headers: [String: String],
        bodyData: Data,
        depth: Int,
        allowRemoteImages: Bool
    ) -> BodyCandidates {
        guard depth < 12 else {
            return BodyCandidates()
        }

        let contentType = (headers["content-type"] ?? "text/plain").lowercased()
        let disposition = (headers["content-disposition"] ?? "").lowercased()
        if disposition.contains("attachment") {
            return BodyCandidates()
        }

        if contentType.hasPrefix("multipart/") {
            guard let boundary = parameter("boundary", in: headers["content-type"] ?? "") else {
                return BodyCandidates()
            }
            var candidates = BodyCandidates()
            for rawPart in multipartParts(bodyData, boundary: boundary) {
                let parsed = splitHeadersAndBody(rawPart)
                let partHeaders = self.headers(from: parsed.headers)
                candidates.append(
                    bodyCandidates(
                        headers: partHeaders,
                        bodyData: parsed.body,
                        depth: depth + 1,
                        allowRemoteImages: allowRemoteImages
                    )
                )
            }
            return candidates
        }

        let decoded = decodeBody(bodyData, headers: headers).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !decoded.isEmpty else {
            return BodyCandidates()
        }
        if contentType.hasPrefix("text/plain") {
            let text = cleanText(decoded)
            return text.isEmpty ? BodyCandidates() : BodyCandidates(plainText: [text])
        }
        if contentType.hasPrefix("text/html") {
            let text = stripHTML(decoded)
            let html = sanitizedHTML(decoded, allowRemoteImages: allowRemoteImages)
            if text.isEmpty && html.isEmpty {
                return BodyCandidates()
            }
            return BodyCandidates(
                htmlText: text.isEmpty ? [] : [text],
                htmlBody: html.isEmpty ? [] : [html]
            )
        }
        return BodyCandidates()
    }

    private static func multipartParts(_ bodyData: Data, boundary: String) -> [Data] {
        guard let rawBody = String(data: bodyData, encoding: .isoLatin1) else {
            return []
        }
        return rawBody
            .components(separatedBy: "--\(boundary)")
            .compactMap { rawPart in
                var part = rawPart
                if part.hasPrefix("--") {
                    return nil
                }
                if part.hasPrefix("\r\n") {
                    part.removeFirst(2)
                } else if part.hasPrefix("\n") {
                    part.removeFirst()
                }
                while part.hasSuffix("\r\n") {
                    part.removeLast(2)
                }
                while part.hasSuffix("\n") {
                    part.removeLast()
                }
                guard !part.isEmpty else {
                    return nil
                }
                return part.data(using: .isoLatin1)
            }
    }

    private static func splitHeadersAndBody(_ data: Data) -> (headers: String, body: Data) {
        let value = String(data: data, encoding: .isoLatin1) ?? ""
        if let range = value.range(of: "\r\n\r\n") {
            let headerText = String(value[..<range.lowerBound])
            let body = String(value[range.upperBound...]).data(using: .isoLatin1) ?? Data()
            return (headerText, body)
        }
        if let range = value.range(of: "\n\n") {
            let headerText = String(value[..<range.lowerBound])
            let body = String(value[range.upperBound...]).data(using: .isoLatin1) ?? Data()
            return (headerText, body)
        }
        return ("", data)
    }

    private static func stripHTML(_ value: String) -> String {
        let text = value
            .replacingOccurrences(of: "(?is)<!--.*?(?:-->|$)", with: " ", options: .regularExpression)
            .replacingOccurrences(of: "(?is)<style\\b[^>]*>.*?(?:</style>|$)", with: " ", options: .regularExpression)
            .replacingOccurrences(of: "(?is)<script\\b[^>]*>.*?(?:</script>|$)", with: " ", options: .regularExpression)
            .replacingOccurrences(of: "(?is)<head\\b[^>]*>.*?(?:</head>|$)", with: " ", options: .regularExpression)
            .replacingOccurrences(of: "(?i)<br\\s*/?>", with: "\n", options: .regularExpression)
            .replacingOccurrences(of: "(?i)</(?:p|div|tr|table|h[1-6]|li)>", with: "\n", options: .regularExpression)
            .replacingOccurrences(of: "(?is)<[^>]+>", with: " ", options: .regularExpression)
        return cleanText(text)
    }

    private static func cleanText(_ value: String) -> String {
        decodeHTMLEntities(value)
            .replacingOccurrences(of: #"[ \t]+"#, with: " ", options: .regularExpression)
            .replacingOccurrences(of: #"\n[ \t]+"#, with: "\n", options: .regularExpression)
            .replacingOccurrences(of: #"\n{3,}"#, with: "\n\n", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func decodeHTMLEntities(_ value: String) -> String {
        let namedEntities = [
            ("&amp;", "&"),
            ("&nbsp;", " "),
            ("&lt;", "<"),
            ("&gt;", ">"),
            ("&quot;", "\""),
            ("&apos;", "'"),
            ("&#39;", "'")
        ]
        var decoded = value
        for _ in 0..<2 {
            for (entity, replacement) in namedEntities {
                decoded = decoded.replacingOccurrences(of: entity, with: replacement, options: .caseInsensitive)
            }
        }
        guard let regex = try? NSRegularExpression(pattern: #"&#(x[0-9A-Fa-f]+|[0-9]+);"#) else {
            return decoded
        }
        let mutable = NSMutableString(string: decoded)
        let matches = regex.matches(in: decoded, range: NSRange(location: 0, length: mutable.length)).reversed()
        for match in matches {
            let raw = mutable.substring(with: match.range(at: 1))
            let number: UInt32?
            if raw.lowercased().hasPrefix("x") {
                number = UInt32(raw.dropFirst(), radix: 16)
            } else {
                number = UInt32(raw, radix: 10)
            }
            if let number, let scalar = UnicodeScalar(number) {
                mutable.replaceCharacters(in: match.range, with: String(scalar))
            }
        }
        return mutable as String
    }

    private static func safeStyleBlocks(from value: String) -> String {
        guard let regex = try? NSRegularExpression(pattern: "(?is)<style\\b[^>]*>(.*?)</style>") else {
            return ""
        }
        let nsValue = value as NSString
        return regex.matches(in: value, range: NSRange(location: 0, length: nsValue.length))
            .map { nsValue.substring(with: $0.range(at: 1)) }
            .map(sanitizeCSS)
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
            .joined(separator: "\n")
    }

    private static func sanitizeCSS(_ value: String) -> String {
        value
            .replacingOccurrences(of: "(?is)@import\\b[^;]*;", with: "", options: .regularExpression)
            .replacingOccurrences(of: "(?is)@font-face\\s*\\{.*?\\}", with: "", options: .regularExpression)
            .replacingOccurrences(of: "(?is)url\\(\\s*\"\\s*(?:https?:)?//[^\"]*\"\\s*\\)", with: "none", options: .regularExpression)
            .replacingOccurrences(of: "(?is)url\\(\\s*'\\s*(?:https?:)?//[^']*'\\s*\\)", with: "none", options: .regularExpression)
            .replacingOccurrences(of: "(?is)url\\(\\s*(?:https?:)?//[^\\s)]+\\s*\\)", with: "none", options: .regularExpression)
            .replacingOccurrences(of: "(?is)expression\\s*\\([^)]*\\)", with: "", options: .regularExpression)
            .replacingOccurrences(of: "(?is)javascript\\s*:", with: "", options: .regularExpression)
    }

    private static func joinedBodyText(_ values: [String]) -> String {
        values
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
            .joined(separator: "\n\n")
    }

    private static func decodeQuotedPrintable(_ data: Data) -> Data {
        let bytes = [UInt8](data)
        var output: [UInt8] = []
        var index = 0
        while index < bytes.count {
            if bytes[index] == 61 {
                if index + 2 < bytes.count, bytes[index + 1] == 13, bytes[index + 2] == 10 {
                    index += 3
                    continue
                }
                if index + 1 < bytes.count, bytes[index + 1] == 10 {
                    index += 2
                    continue
                }
                if index + 2 < bytes.count,
                   let high = hexValue(bytes[index + 1]),
                   let low = hexValue(bytes[index + 2]) {
                    output.append(high * 16 + low)
                    index += 3
                    continue
                }
            }
            output.append(bytes[index])
            index += 1
        }
        return Data(output)
    }

    private static func hexValue(_ byte: UInt8) -> UInt8? {
        switch byte {
        case 48...57:
            return byte - 48
        case 65...70:
            return byte - 55
        case 97...102:
            return byte - 87
        default:
            return nil
        }
    }

    private static func parameter(_ name: String, in value: String) -> String? {
        let parts = value.split(separator: ";").dropFirst()
        for part in parts {
            let pair = part.split(separator: "=", maxSplits: 1)
            guard pair.count == 2 else {
                continue
            }
            let key = pair[0].trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            if key == name.lowercased() {
                return pair[1]
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                    .trimmingCharacters(in: CharacterSet(charactersIn: "\""))
            }
        }
        return nil
    }

    private static func internalDate(from value: String) -> Date? {
        guard let regex = try? NSRegularExpression(pattern: #"INTERNALDATE "([^"]+)""#) else {
            return nil
        }
        let nsValue = value as NSString
        guard let match = regex.firstMatch(in: value, range: NSRange(location: 0, length: nsValue.length)) else {
            return nil
        }
        let raw = nsValue.substring(with: match.range(at: 1))
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "dd-MMM-yyyy HH:mm:ss Z"
        return formatter.date(from: raw)
    }

    private static func mailDate(from value: String) -> Date? {
        let formats = [
            "EEE, d MMM yyyy HH:mm:ss Z",
            "EEE, dd MMM yyyy HH:mm:ss Z",
            "d MMM yyyy HH:mm:ss Z",
            "dd MMM yyyy HH:mm:ss Z"
        ]
        for format in formats {
            let formatter = DateFormatter()
            formatter.locale = Locale(identifier: "en_US_POSIX")
            formatter.dateFormat = format
            if let date = formatter.date(from: value) {
                return date
            }
        }
        return nil
    }
}

private extension CFStringEncoding {
    var nonInvalid: CFStringEncoding? {
        self == kCFStringEncodingInvalidId ? nil : self
    }
}
