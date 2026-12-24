import Foundation

public enum EPUBDiagnosticCode: String, Equatable, Sendable {
    case missingTitle, missingAuthor, missingLanguage, missingIdentifier, missingCover
    case emptyReadingOrder, repeatedSpineResource, missingNavigation, invalidPrimaryIdentifier
    case missingResource, invalidXML, invalidSpineMedia, missingLinkedResource, uninspectedResource
}

public enum EPUBDiagnosticSeverity: Equatable, Sendable { case warning, error, limitation }

public struct EPUBDiagnostic: Equatable, Sendable {
    public let code: EPUBDiagnosticCode
    public let resource: String?
    public let reference: String?

    public var severity: EPUBDiagnosticSeverity {
        switch code {
        case .missingResource, .invalidXML, .emptyReadingOrder, .invalidPrimaryIdentifier, .missingTitle, .missingLanguage, .missingIdentifier, .missingNavigation:
            return .error
        case .uninspectedResource: return .limitation
        default: return .warning
        }
    }

    init(_ code: EPUBDiagnosticCode, resource: String? = nil, reference: String? = nil) {
        self.code = code
        self.resource = resource
        self.reference = reference
    }
}

public struct EPUBDiagnosticReport: Sendable {
    public static let rowLimit = 250
    public private(set) var issues: [EPUBDiagnostic] = []
    public private(set) var errorCount = 0
    public private(set) var warningCount = 0
    public private(set) var limitationCount = 0
    public var count: Int { errorCount + warningCount + limitationCount }

    mutating func add(_ issue: EPUBDiagnostic) {
        switch issue.severity {
        case .error: errorCount += 1
        case .warning: warningCount += 1
        case .limitation: limitationCount += 1
        }
        if issues.count < Self.rowLimit { issues.append(issue) }
    }
}
