import Foundation

/// Local inspection only. Never serialize passwords, identity paths, or OS diagnostic strings.
enum ReviewCredential: Sendable {
    case available(String)
    case unavailable(SigningIdentityProblem)
}

// Fixed protocol vocabulary only; no arbitrary OID, OpenSSL error, path or identity data.
enum P12HeaderLabel:String,Sendable {
    case hmacSHA1="HMAC-SHA-1", hmacSHA256="HMAC-SHA-256", hmacSHA384="HMAC-SHA-384", hmacSHA512="HMAC-SHA-512"
    case pbmac1="PBMAC1", pbes2="PBES2", pbkdf2="PBKDF2"
    case aes128="AES-128-CBC", aes192="AES-192-CBC", aes256="AES-256-CBC"
    case pbeRC240="PBE-SHA1-RC2-40", pbeRC2128="PBE-SHA1-RC2-128", pbe3DES="PBE-SHA1-3DES", pbe2DES="PBE-SHA1-2-key-3DES"
}
enum P12FailureStage:Sendable { case unknown, integrityUnavailable, authenticatedContent }

// Stable schema names only. Never retain or display private profile values from an error.
enum ProvisionField:String,Sendable {
    case creation="CreationDate", expiration="ExpirationDate", team="TeamIdentifier", prefixes="ApplicationIdentifierPrefix"
    case grants="Entitlements", appID="Entitlements.application-identifier", teamGrant="Entitlements.com.apple.developer.team-identifier"
    case certificates="DeveloperCertificates",platform="Platform", allDevices="ProvisionsAllDevices", devices="ProvisionedDevices"
    case ppq="PPQCheck", der="DER-Encoded-Profile", debug="Entitlements.get-task-allow", keychain="Entitlements.keychain-access-groups"
}

enum ProfileImportReadStep:String,Sendable {
    case selected = "PROFILE-SOURCE-READ", privateCopy = "PROFILE-STAGED-READ", envelopeDigest = "PROFILE-ENVELOPE-DIGEST"
}

enum SigningIdentityProblem: Error, Equatable, Sendable {
    case protectedDataUnavailable, secretMissing, savedCredentialUnreadable, legacyConflict
    case alreadyPresent, selectionChanged, certificateNotListed, certificateDate, profileDate
    case keychainInteraction(Int32), keychainDenied(Int32), keychainUnavailable(Int32)
    case profileUnreadable, fileUnavailable, invalidContainer, passwordOrIntegrity, unsupportedContainer, missingIntegrity, pbmac1Unavailable, incompleteIdentity, unreadableLeaf

    case profileCMS, profilePlist, profileField(ProvisionField), profileImportRead(ProfileImportReadStep)
    case unsupportedProtection(P12FailureStage,[P12HeaderLabel])

    var explanation: String {
        switch self {
        case .alreadyPresent: return "A saved credential already exists. It was not overwritten. Check the entry again."
        case .selectionChanged: return "The selected identity or profile changed. Check the entry again."
        case .certificateNotListed: return "Select a profile that lists this certificate."
        case .certificateDate: return "Choose a currently valid signing certificate."
        case .profileDate: return "Download a current profile from your developer account."
        case .protectedDataUnavailable: return "Protected data is unavailable. Unlock this device, then check again."
        case .secretMissing: return "The saved password was not found. Add the original identity as a new entry without deleting the old one."
        case .keychainInteraction: return "Keychain interaction is unavailable. Return to the foreground and check again."
        case .keychainDenied: return "Keychain access was denied. Check the app’s signing identity and access permissions."
        case .savedCredentialUnreadable, .keychainUnavailable: return "The saved credential could not be read. Check the selected entry again."
        case .legacyConflict: return "The saved and legacy credentials disagree. Neither was replaced."
        case .profileImportRead: return "Feather could not finish reading or verifying this provisioning profile. Select the downloaded file again."
        case .profileCMS: return "The selected file is not a complete CMS provisioning profile."
        case .profilePlist: return "The provisioning profile’s signed contents are not a readable property-list dictionary."
        case .profileField: return "A required provisioning profile field is missing or has an unsupported value."
        case .profileUnreadable: return "Select an intact provisioning profile from your developer account."
        case .fileUnavailable: return "The selected PKCS#12 file is missing, unreadable, or changed. Select the original file again."
        case .invalidContainer: return "The PKCS#12 container is invalid or incomplete. Select an intact identity file."
        case .passwordOrIntegrity: return "The saved password did not open this PKCS#12 file, or its contents are damaged."
        case .unsupportedProtection(.authenticatedContent,_):
            return "The file’s integrity check passed, but this reader cannot open its contents under the current security settings. Keep the original and request a new export from the source of this signing identity."
        case .unsupportedProtection(.integrityUnavailable,_):
            return "This reader could not verify the file’s integrity under the current security settings. This does not establish that the password is wrong."
        case .unsupportedContainer, .unsupportedProtection(.unknown,_): return "This PKCS#12 file was read, but a protection algorithm is unavailable under the current security settings. This does not establish that the password is wrong."
        case .missingIntegrity: return "This PKCS#12 file is missing the required integrity check. It was not imported."
        case .pbmac1Unavailable: return "The current reader cannot verify this PKCS#12 file’s PBMAC1 integrity protection. It was not imported."
        case .incompleteIdentity: return "The PKCS#12 file has no matching certificate and private key."
        case .unreadableLeaf: return "The selected leaf certificate metadata could not be read."
        }
    }
    func displayText(using localize:(String)->String)->String {
        let main=localize(explanation)
        return safeDetail.map { main+"\n"+$0 } ?? main
    }
    var safeDetail: String? {
        switch self {
        case let .profileImportRead(step): return step.rawValue
        case let .profileField(field): return field.rawValue
        case let .unsupportedProtection(_,labels) where !labels.isEmpty:
            return NSLocalizedString("Declared protection",tableName:"SigningReview",comment:"") + ": " + labels.map(\.rawValue).joined(separator:", ")
        case let .keychainInteraction(s), let .keychainDenied(s), let .keychainUnavailable(s): return "OSStatus \(s)"
        default: return nil
        }
    }
}
