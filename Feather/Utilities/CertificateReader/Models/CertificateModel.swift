//
//  Certificate.swift
//  feather
//
//  Created by samara on 5/18/24.
//  Copyright (c) 2024 Samara M (khcrysalis)
//

import Foundation

/// A display / registration view of the embedded property list, never an
/// authorization token or a reconstruction of the opaque signed CMS or DER.
struct Certificate {
    let AppIDName:String?, Name:String?, TeamName:String?, UUID:String?
    let ApplicationIdentifierPrefix:[String]?, Platform:[String]?, TeamIdentifier:[String]
    let CreationDate:Date, ExpirationDate:Date
    let IsXcodeManaged:Bool?, PPQCheck:Bool?, ProvisionsAllDevices:Bool?
    let ProvisionedDevices:[String]?, DeveloperCertificates:[Data]?, derEncodedProfile:Data?
    let Entitlements:[String:AnyCodable]?
    let TimeToLive:Int?, Version:Int?

    init(profile p:[String:Any]) throws {
        guard let start=p["CreationDate"] as? Date else {throw SigningIdentityProblem.profileField(.creation)}
        guard let end=p["ExpirationDate"] as? Date,end>start else {throw SigningIdentityProblem.profileField(.expiration)}
        guard let teams=p["TeamIdentifier"] as? [String],!teams.isEmpty else {throw SigningIdentityProblem.profileField(.team)}
        CreationDate=start;ExpirationDate=end;TeamIdentifier=teams
        AppIDName=p["AppIDName"] as? String;Name=p["Name"] as? String;TeamName=p["TeamName"] as? String;UUID=p["UUID"] as? String
        TimeToLive=p["TimeToLive"] as? Int;Version=p["Version"] as? Int
        Platform=p["Platform"] as? [String];ApplicationIdentifierPrefix=p["ApplicationIdentifierPrefix"] as? [String]
        DeveloperCertificates=p["DeveloperCertificates"] as? [Data];derEncodedProfile=p["DER-Encoded-Profile"] as? Data
        PPQCheck=ReviewClaims.boolean(p["PPQCheck"]);ProvisionsAllDevices=ReviewClaims.boolean(p["ProvisionsAllDevices"])
        IsXcodeManaged=ReviewClaims.boolean(p["IsXcodeManaged"]);ProvisionedDevices=p["ProvisionedDevices"] as? [String]
        Entitlements=(p["Entitlements"] as? [String:Any])?.mapValues(AnyCodable.init)
    }
}
