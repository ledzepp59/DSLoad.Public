import Foundation

public enum SynologyError: Error, Sendable, Equatable {
    /// DSM demande un code de double authentification (erreur 403).
    case otpRequired
    /// Le code OTP fourni est refusé (erreur 404).
    case otpInvalid
    case invalidCredentials
    case accountDisabled
    case permissionDenied
    case ipBlocked
    case passwordExpired
    case sessionExpired
    case apiUnavailable(String)
    case destinationMissing
    case destinationDenied
    case taskLimitReached
    case invalidTask
    case noReachableEndpoint
    /// Aucune adresse ne répond ; une ligne par adresse essayée, avec la cause.
    case endpointsFailed([String])
    case invalidResponse
    /// Réponse de DSM dans un format que DSLoad ne connaît pas (détail pour le journal).
    case unexpectedFormat(String)
    /// Une opération de fond sur le NAS (extraction, déplacement) ne s'est pas terminée à temps.
    case operationTimedOut
    case api(code: Int, api: String)
    /// L'adresse mène à un autre NAS que celui de la fiche (même box, même port, même
    /// identifiant QuickConnect…).
    case wrongNAS(host: String, model: String?)

    static func from(code: Int, api: String) -> SynologyError {
        // Codes communs à toutes les API.
        switch code {
        case 102, 103, 104: return .apiUnavailable(api)
        case 105: return .permissionDenied
        case 106, 107, 119: return .sessionExpired
        default: break
        }
        if api == SynologyAPI.auth {
            switch code {
            case 400: return .invalidCredentials
            case 401: return .accountDisabled
            case 402: return .permissionDenied
            case 403, 406: return .otpRequired
            case 404: return .otpInvalid
            case 407: return .ipBlocked
            case 408, 409, 410: return .passwordExpired
            default: break
            }
        }
        if api.hasPrefix("SYNO.DownloadStation") {
            switch code {
            case 401: return .taskLimitReached
            case 402: return .destinationDenied
            case 403, 406: return .destinationMissing
            case 404, 405: return .invalidTask
            default: break
            }
        }
        if api == SynologyAPI.fileStationExtract {
            switch code {
            case 408: return .destinationMissing
            default: break
            }
        }
        return .api(code: code, api: api)
    }
}

extension SynologyError: LocalizedError {
    public var errorDescription: String? {
        switch self {
        case .otpRequired: "Code de vérification en deux étapes requis."
        case .otpInvalid: "Le code de vérification est incorrect ou expiré."
        case .invalidCredentials: "Compte ou mot de passe incorrect."
        case .accountDisabled: "Ce compte est désactivé sur le NAS."
        case .permissionDenied: "Accès refusé. Vérifiez que le compte a le droit d'utiliser Download Station."
        case .ipBlocked: "Cette adresse IP est bloquée par le NAS (trop de tentatives)."
        case .passwordExpired: "Le mot de passe a expiré : changez-le dans DSM."
        case .sessionExpired: "La session a expiré."
        case let .apiUnavailable(api): "L'API \(api) n'est pas disponible. Download Station est-il installé ?"
        case .destinationMissing: "Le dossier de destination n'existe pas (ou aucun dossier par défaut n'est défini dans Download Station)."
        case .destinationDenied: "Le compte n'a pas accès au dossier de destination."
        case .taskLimitReached: "Nombre maximal de tâches atteint dans Download Station."
        case .invalidTask: "Tâche introuvable."
        case .noReachableEndpoint: "Le NAS est injoignable : aucune adresse n'est renseignée."
        case let .endpointsFailed(details):
            details.count == 1 ? "Injoignable : \(details[0])" : "Injoignable :\n" + details.map { "• \($0)" }.joined(separator: "\n")
        case .invalidResponse: "Réponse inattendue du NAS."
        case let .unexpectedFormat(detail): "Format de réponse inattendu de Download Station : \(detail). Copiez le journal technique (menu ⋯) pour l'analyse."
        case .operationTimedOut: "L'opération est toujours en cours sur le NAS ; vérifiez dans File Station."
        case let .api(code, api) where api == SynologyAPI.fileStationExtract:
            switch code {
            case 1400: "L'extraction a échoué."
            case 1401: "Ce fichier n'est pas une archive lisible."
            case 1402: "L'archive est endommagée ou incomplète."
            case 1403: "Mot de passe d'archive incorrect ou manquant."
            case 1404: "Impossible de lire le contenu de l'archive."
            default: "Erreur d'extraction \(code)."
            }
        case let .api(code, api): "Erreur \(code) renvoyée par \(api)."
        case let .wrongNAS(host, model):
            "\(host) mène à un autre NAS\(model.map { " (\($0))" } ?? "") que celui de cette fiche. Hors de chez vous, chaque NAS a besoin de sa propre adresse : un port différent redirigé par la box (ex. monnas3.synology.me:5002) ou son propre identifiant QuickConnect. Corrigez « Accès distant » / « QuickConnect » dans la fiche."
        }
    }
}

extension TransportError: LocalizedError {
    public var errorDescription: String? {
        switch self {
        case let .untrustedCertificate(host, _): "Le certificat de \(host) n'est pas reconnu."
        case let .unreachable(message): message
        case .timedOut: "Le NAS ne répond pas (délai dépassé)."
        case let .httpStatus(code): "Erreur HTTP \(code)."
        }
    }
}
