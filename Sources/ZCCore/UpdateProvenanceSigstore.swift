import Foundation

// Where the provenance verifier meets the updater (0.4.0). The verifier (`SigstoreVerifier`)
// answers whether a bundle proves an archive's SHA-256 and names the file its attestation gives
// that digest; the updater's decisions (`HelperUpdate.judge`, `UpdateMaintenance.verifyUpdate`)
// take an `UpdateProvenance`. This is the one place that turns the first into the second, so
// that the helper and the release workflow's `verify-update` hold the name to the same rule.

extension UpdateProvenance {
    /// `.proven` only when the verifier proved the archive AND its attestation names exactly the
    /// file that was handed over. The digest is what binds; the name is held to it as well,
    /// because the attestation of one release's archive must not pass for an archive given
    /// another release's name (the version a user is told about comes from that name before the
    /// bundle inside is read).
    ///
    /// - Parameters:
    ///   - verified: what `SigstoreVerifier.verify` answered for the archive's SHA-256.
    ///   - expectedZipName: the archive's file name, as the caller knows it (the submission's file
    ///     name, or the name of the file `verify-update` was given): a bare name, no folder.
    public static func from(_ verified: Result<SigstoreProvenance, SigstoreRefusal>, expectedZipName: String) -> UpdateProvenance {
        guard case .success(let provenance) = verified, !expectedZipName.isEmpty,
              provenance.subjectName == expectedZipName else { return .refused }
        return .proven(subjectName: provenance.subjectName)
    }
}

extension UpdateMaintenance {
    /// `verify-update` from the verifier's own answer: the bundle proves the archive, its
    /// attestation names exactly this archive's file, and that name is a release's
    /// (`verifyUpdate(zipPath:provenance:)`).
    public static func verifyUpdate(zipPath: String, verified: Result<SigstoreProvenance, SigstoreRefusal>) -> Bool {
        verifyUpdate(zipPath: zipPath, provenance: UpdateProvenance.from(verified, expectedZipName: fileName(ofPath: zipPath)))
    }
}
