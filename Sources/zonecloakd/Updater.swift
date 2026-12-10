import CryptoKit
import Darwin
import Foundation
import ZCCore
import ZCMac

/// Installing an update (0.4.0; `HelperUpdate` decides, this carries it out). The agent downloads
/// an archive and its provenance bundle into the owner's updates folder and names the two files
/// (`HelperRequest.installUpdate`); no administrator is asked, because the helper installs only
/// what it proves itself:
///
/// 1. On a queue of its own, one submission at a time (a second one meanwhile is refused at once).
/// 2. Both files are opened as the owner's files, but safely as root: the folders from the owner's
///    home down are opened one by one without following a link, the files without following one
///    and without blocking; each must be a regular file of the owner's with one link and within its
///    size (`HelperUpdate.submittedShape`, `stagingFailure`). They are copied from the open
///    descriptors into a fresh stage in root's own folder (`HelperUpdate.stageTemplate`), counted
///    and the archive hashed while copied. From here on only root's copies are read.
/// 3. The provenance bundle must prove the copy's SHA-256 with the trust in use
///    (`SigstoreVerifier`, `UpdateProvenance.from`); only then is the archive unpacked.
/// 4. The installer's own checks of the unpacked bundle (`UpdateBundleFacts`), the installed
///    version from root's own Info.plist and the running macOS go to the judge.
/// 5. Accepted: the marker (`HelperUpdate.markerFile`), the one-shot job's definition, the answer
///    to the agent, and only then `launchctl bootstrap system` of the job, which runs the NEW
///    bundle's own `update-root.sh`. A job that cannot be started leaves a result that says so.
///
/// Nothing here logs a path, a name of the user's or a version the judge did not accept.
extension Helper {
    // MARK: The request

    func installUpdate(_ submission: UpdateSubmission, reply: @escaping (Data) -> Void) {
        dispatchPrecondition(condition: .onQueue(core))
        guard mode == .daemon, !updateBusy else {
            log.write("an update was submitted while another one is examined: " + UpdateDecision.refuse(.busy).description)
            send(.update(.refused(.busy)), reply)
            return
        }
        updateBusy = true
        let owner = self.owner
        let home = ownerHome
        let trust = updateTrust
        log.write("an update was submitted" + (testTrustInUse ? "; test trust in use" : ""))
        updateQueue.async { [self] in
            let examined = UpdateExamination.run(submission, owner: owner, home: home, trust: trust, log: log)
            core.async { self.decideUpdate(examined, owner: owner, reply: reply) }
        }
    }

    /// The judge's word on what was examined, and what follows from it. On the core queue.
    private func decideUpdate(_ examined: UpdateExamination, owner: uid_t, reply: @escaping (Data) -> Void) {
        dispatchPrecondition(condition: .onQueue(core))
        var facts = examined.facts
        // A job launchd still runs counts as in flight however old its marker: a second job would
        // take its marker, result and stage from under it.
        facts.updateInFlight = HelperUpdate.isFresh(Helper.readUpdateMarker(), now: now) || Helper.updateJobRuns()
        var decision = HelperUpdate.judge(facts)
        var started: (marker: UpdateMarker, job: Data)?
        if case .accept(let version, let digest) = decision {
            started = prepareJob(stage: examined.stage, version: version, digest: digest, decision: decision, owner: owner)
            if started == nil { decision = .refuse(.notStarted) }
        }
        log.write("\(decision)" + (testTrustInUse ? "; test trust in use" : ""))
        guard let job = started else {
            send(.update(UpdateReply(decision)), reply)
            let stage = examined.stage
            updateQueue.async { [self] in
                if let stage = stage { UpdateFiles.removeStage(stage) }
                core.async { self.updateBusy = false }
            }
            return
        }
        // The agent hears first: once the job runs, this helper and the agent are replaced.
        send(.update(UpdateReply(decision)), reply)
        updateQueue.async { [self] in
            // A job of an earlier attempt that ended without taking itself out of launchd (it does
            // so last) would make the bootstrap fail: it is not running (`updateInFlight`), so out.
            _ = Runner.run("/bin/launchctl", ["bootout", "system/" + HelperUpdate.jobLabel], timeout: 10)
            let bootstrap = Runner.run("/bin/launchctl", ["bootstrap", "system", HelperUpdate.jobFile], timeout: 30)
            core.async {
                self.updateBusy = false
                self.stagesClean = false
                guard !bootstrap.succeeded else {
                    self.log.write("the update job started")
                    return
                }
                // launchd may have loaded and started the job before launchctl's answer came: the
                // marker stays (it keeps the stage and stops the old helper's thaw), and settling
                // decides once launchd says whether the job runs.
                guard !bootstrap.timedOut else {
                    self.log.write("the update job's start was not confirmed in time; the marker stays")
                    return
                }
                // Nothing was changed. The agent learns it from the result, as from the job's.
                self.log.write("the update job could not be started (launchctl \(bootstrap.timedOut ? "timed out" : "said \(bootstrap.status)"))")
                unlink(HelperUpdate.markerFile)
                if let result = HelperUpdate.notStartedResult(marker: job.marker, now: self.now) {
                    RootFiles.write(result.encoded(), to: HelperUpdate.resultFile, mode: 0o644)
                }
                self.settleUpdate()
            }
        }
    }

    /// Writes the marker and the job's definition for an accepted update; `nil` (and nothing left
    /// behind) when either cannot be written.
    private func prepareJob(stage: String?, version: ReleaseVersion, digest: String, decision: UpdateDecision,
                            owner: uid_t) -> (marker: UpdateMarker, job: Data)? {
        guard let stage = stage, let marker = HelperUpdate.marker(for: decision, now: now),
              let arguments = HelperUpdate.jobArguments(stagedApp: stage + "/" + HelperUpdate.unpackedName + "/" + HelperUpdate.appName,
                                                        zip: stage + "/" + HelperUpdate.stagedZipName, zipSHA256: digest,
                                                        version: version, ownerUID: owner),
              let job = HelperUpdate.jobDefinition(arguments: arguments, logPath: HelperUpdate.jobLogFile) else { return nil }
        guard RootFiles.write(marker.encoded(), to: HelperUpdate.markerFile) else {
            log.write("the update marker could not be written")
            return nil
        }
        guard RootFiles.write(job, to: HelperUpdate.jobFile, mode: 0o644) else {
            log.write("the update job could not be written")
            unlink(HelperUpdate.markerFile)
            return nil
        }
        // The result of an earlier attempt goes, and so does the last job's log: what the agent
        // and an administrator find next is this attempt's.
        unlink(HelperUpdate.resultFile)
        unlink(HelperUpdate.jobLogFile)
        return (marker, job)
    }

    // MARK: The marker, probation, the stages

    /// At the start: the test trust, whether this helper starts under an update that is not
    /// confirmed yet (probation: `HelperUpdate.onProbation`), and the marker settled.
    func startUpdates() {
        dispatchPrecondition(condition: .onQueue(core))
        loadTestTrust()
        let marker = Helper.readUpdateMarker()
        if HelperUpdate.onProbation(startedUnder: marker, now: now) {
            startedUnderMarker = marker
            updateProbation = true
            log.write("started while an update is under way: what is frozen stays frozen, no fix and no zone until it is done")
        }
        settleUpdate()
    }

    /// At the start and every second: the marker as the file holds it now (`HelperUpdate.settle`),
    /// probation, and the stages of updates that are over.
    func settleUpdate() {
        dispatchPrecondition(condition: .onQueue(core))
        guard mode == .daemon else { return }
        var info = Darwin.stat()
        let present = lstat(HelperUpdate.markerFile, &info) == 0
        let marker = present ? Helper.readUpdateMarker() : nil
        let result = present ? Helper.readUpdateResult() : nil
        var step = HelperUpdate.settle(present: present, marker: marker, result: result, now: now)
        if case .clear(let writing) = step, writing != nil, Helper.updateJobRuns() {
            step = HelperUpdate.settle(present: present, marker: marker, result: result, now: now, jobRunning: true)
        }
        if case .clear(let writing) = step {
            if let result = writing {
                RootFiles.write(result.encoded(), to: HelperUpdate.resultFile, mode: 0o644)
                log.write("an update job ended without its result: " + result.description)
            }
            unlink(HelperUpdate.markerFile)
            log.write("the update marker was cleared")
        }
        let probation = startedUnderMarker != nil && HelperUpdate.onProbation(startedUnder: step == .wait ? marker : nil, now: now)
        let ended = updateProbation && !probation
        if ended {
            log.write("the update is over: probation ends")
            startedUnderMarker = nil
        }
        updateProbation = probation
        if ended {
            // The router block and the region fix waited (review PROBATION-1): they look again now,
            // after this pass (at the start `settleUpdate` runs before the events are set up).
            // The lease pin and the system DNS fix look at every reading of the network anyway.
            core.async { [self] in
                if routerBlockConcerned { considerRouterBlock("the update's probation ended") }
                considerDeviceRegion("the update's probation ended")
            }
        }
        // A stage stays while its job may still run from it; then it goes.
        if step != .wait, !updateBusy, !stagesClean {
            stagesClean = true
            updateQueue.async { UpdateFiles.removeStages() }
        }
    }

    /// Whether launchd runs the one-off update job now. Asked only for a marker that is no
    /// longer fresh, so seldom. `launchctl print` names a running service's state and pid. [unverified
    /// on CI: the output's wording on macOS 15, 26 and 27.] Anything else, a failure or a timeout
    /// included, reads as not running: the marker then goes as before.
    static func updateJobRuns() -> Bool {
        let printed = Runner.run("/bin/launchctl", ["print", "system/" + HelperUpdate.jobLabel], timeout: 5)
        guard printed.succeeded else { return false }
        return printed.output.contains("state = running")
    }

    /// The marker file's content, when it is one; `nil` otherwise.
    static func readUpdateMarker() -> UpdateMarker? {
        RootFiles.read(HelperUpdate.markerFile, maxBytes: UpdateLimits.markerBytes).flatMap(UpdateMarker.parse)
    }

    static func readUpdateResult() -> UpdateResult? {
        RootFiles.read(HelperUpdate.resultFile, maxBytes: UpdateLimits.resultBytes).flatMap(UpdateResult.parse)
    }

    // MARK: The trust

    /// The published trust, or the test trust root put into the helper's own folder (CI only):
    /// a regular file of root's, 0600, no link, within the size of a trust file, that parses. A
    /// file that is there and fails any of that is not used, and said so.
    func loadTestTrust() {
        updateTrust = SigstoreTrust.production
        testTrustInUse = false
        let descriptor = open(HelperUpdate.testTrustFile, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        guard descriptor >= 0 else {
            var info = Darwin.stat()
            if lstat(HelperUpdate.testTrustFile, &info) == 0 { log.write("a test trust file is there but cannot be opened: not used") }
            return
        }
        defer { close(descriptor) }
        var info = Darwin.stat()
        guard fstat(descriptor, &info) == 0,
              HelperUpdate.testTrustFileIsTrusted(ownerUID: info.st_uid, mode: UInt32(info.st_mode),
                                                  isRegularFile: (info.st_mode & S_IFMT) == S_IFREG, bytes: Int(info.st_size)),
              let data = RootFiles.readAll(descriptor, limit: SigstoreTrust.maxFileBytes),
              let trust = SigstoreTrust(json: data), trust.isUsable else {
            log.write("a test trust file is there but is not root's alone or cannot be read: not used")
            return
        }
        updateTrust = trust
        testTrustInUse = true
        log.write("test trust in use")
    }
}

// MARK: - The examination

/// Steps 2 to 4 of an update, off the core queue: what the judge needs, and the stage it made.
struct UpdateExamination {
    var facts: UpdateJudgeFacts
    /// The stage made for this submission; `nil` when none was made.
    var stage: String?

    static func run(_ submission: UpdateSubmission, owner: uid_t, home: String, trust: SigstoreTrust, log: HelperLog) -> UpdateExamination {
        var examined = UpdateExamination(facts: UpdateJudgeFacts(updateInFlight: false, staging: .failed(.unreadable), provenance: nil,
                                                                 bundle: nil, installedVersion: nil, systemVersion: nil),
                                         stage: nil)
        let zipName = (submission.zipPath as NSString).lastPathComponent
        let bundleName = (submission.bundlePath as NSString).lastPathComponent

        // 2. The owner's two files, opened safely, copied into root's stage.
        guard let folder = UpdateFiles.openUpdatesFolder(home: home, owner: owner) else {
            log.write("update: the updates folder cannot be opened as the owner's without a link")
            return examined
        }
        defer { close(folder) }
        let zip = UpdateFiles.openSubmitted(in: folder, name: zipName, owner: owner)
        let bundle = UpdateFiles.openSubmitted(in: folder, name: bundleName, owner: owner)
        defer {
            if zip.descriptor >= 0 { close(zip.descriptor) }
            if bundle.descriptor >= 0 { close(bundle.descriptor) }
        }
        if let failure = HelperUpdate.stagingFailure(zip: zip.shape, bundle: bundle.shape) {
            examined.facts.staging = .failed(failure)
            return examined
        }
        guard let stage = UpdateFiles.makeStage() else {
            examined.facts.staging = .failed(.copy)
            return examined
        }
        examined.stage = stage
        let stagedZip = stage + "/" + HelperUpdate.stagedZipName
        guard let zipCopy = UpdateFiles.copy(from: zip.descriptor, to: stagedZip, cap: UpdateLimits.zipBytes, hash: true, keep: false),
              let digest = zipCopy.sha256,
              let bundleCopy = UpdateFiles.copy(from: bundle.descriptor, to: stage + "/" + HelperUpdate.stagedBundleName,
                                                cap: UpdateLimits.bundleBytes, hash: false, keep: true),
              let bundleData = bundleCopy.data else {
            examined.facts.staging = .failed(.copy)
            return examined
        }
        examined.facts.staging = .staged(zipSHA256: digest)

        // 3. Provenance, of root's copy.
        guard let artifact = SigstoreVerifier.digest(fromHex: digest) else { return examined }
        let verified = SigstoreVerifier.verify(bundle: bundleData, artifactSHA256: artifact, trust: trust, crypto: CryptoKitSignatureChecker())
        if case .failure(let refusal) = verified { log.write("update: the provenance check refused (\(refusal.rawValue))") }
        examined.facts.provenance = UpdateProvenance.from(verified, expectedZipName: zipName)
        guard HelperUpdate.mayUnpack(staging: examined.facts.staging, provenance: examined.facts.provenance) else { return examined }

        // 4. The proven archive, unpacked and checked as the installer checks it.
        examined.facts.bundle = UpdateFiles.unpackAndInspect(stage: stage, zip: stagedZip)
        examined.facts.installedVersion = UpdateFiles.installedVersion()
        examined.facts.systemVersion = SystemFacts.osVersionText()
        return examined
    }
}

// MARK: - Files

/// The file work of an update, as root. Blocking: on the update queue only.
enum UpdateFiles {
    /// The owner's updates folder, opened from the home down one folder at a time, never through a
    /// link: the home must be a folder of the owner's; each folder below is opened with
    /// O_NOFOLLOW|O_DIRECTORY, which refuses a link. The descriptor of the updates folder, or `nil`.
    static func openUpdatesFolder(home: String, owner: uid_t) -> Int32? {
        guard owner != 0, let parts = HelperUpdate.updatesFolderParts(userHome: home) else { return nil }
        var current = open(home, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard current >= 0 else { return nil }
        var info = Darwin.stat()
        guard fstat(current, &info) == 0, (info.st_mode & S_IFMT) == S_IFDIR, info.st_uid == owner else {
            close(current)
            return nil
        }
        for part in parts {
            // [unverified] openat as the Darwin overlay imports it (descriptor, path, flags).
            let next = openat(current, part, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
            close(current)
            guard next >= 0 else { return nil }
            current = next
        }
        return current
    }

    /// One submitted file in the updates folder, opened without following a link and without
    /// blocking (a FIFO), with its shape as `fstat` of that descriptor says
    /// (`HelperUpdate.submittedShape`). The descriptor is -1 when it could not be opened.
    static func openSubmitted(in folder: Int32, name: String, owner: uid_t) -> (descriptor: Int32, shape: UpdateFileShape?) {
        let descriptor = openat(folder, name, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        guard descriptor >= 0 else { return (-1, nil) }
        var info = Darwin.stat()
        guard fstat(descriptor, &info) == 0 else { return (descriptor, nil) }
        let shape = HelperUpdate.submittedShape(isRegularFile: (info.st_mode & S_IFMT) == S_IFREG, bytes: Int64(info.st_size),
                                                fileOwner: info.st_uid, linkCount: Int(info.st_nlink), owner: owner)
        return (descriptor, shape)
    }

    /// A fresh stage: a new folder of root's alone (`mkdtemp`, 0700) in the update folder, which
    /// `RootFiles.prepareDirectories` made root's.
    static func makeStage() -> String? {
        guard RootFiles.isRootDirectory(HelperUpdate.stageDirectory) else { return nil }
        var template = Array(HelperUpdate.stageTemplate.utf8CString)
        let made = template.withUnsafeMutableBufferPointer { buffer -> Bool in
            guard let base = buffer.baseAddress else { return false }
            return mkdtemp(base) != nil
        }
        guard made else { return nil }
        let path = String(cString: template)
        guard chown(path, 0, 0) == 0, chmod(path, 0o700) == 0, RootFiles.isRootDirectory(path) else {
            removeStage(path)
            return nil
        }
        return path
    }

    /// Copies what `source` holds into a new root-only file (0600, created here), at most `cap`
    /// bytes: one more fails the copy (the file grew since `fstat`). With `hash`, the SHA-256 of
    /// the bytes copied (lowercase hex); with `keep`, the bytes themselves. `nil` when anything
    /// failed; the partial file is then removed.
    static func copy(from source: Int32, to path: String, cap: Int, hash: Bool, keep: Bool) -> (bytes: Int, sha256: String?, data: Data?)? {
        let target = open(path, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard target >= 0 else { return nil }
        var hasher = CryptoKit.SHA256()
        var kept = Data()
        var total = 0
        var chunk = [UInt8](repeating: 0, count: 256 * 1024)
        var ok = fchown(target, 0, 0) == 0 && fchmod(target, 0o600) == 0
        while ok {
            let count = Darwin.read(source, &chunk, chunk.count)
            if count == 0 { break }
            if count < 0 {
                if errno == EINTR || errno == EAGAIN { continue }
                ok = false
                break
            }
            total += count
            guard total <= cap else {
                ok = false
                break
            }
            ok = chunk.withUnsafeBytes { buffer -> Bool in
                let part = UnsafeRawBufferPointer(rebasing: buffer[0..<count])
                if hash { hasher.update(bufferPointer: part) }
                if keep { kept.append(contentsOf: part) }
                return writeAll(target, part)
            }
        }
        ok = ok && fsync(target) == 0
        close(target)
        guard ok else {
            unlink(path)
            return nil
        }
        return (total, hash ? hex(hasher.finalize()) : nil, keep ? kept : nil)
    }

    private static func writeAll(_ descriptor: Int32, _ bytes: UnsafeRawBufferPointer) -> Bool {
        guard let base = bytes.baseAddress else { return true }
        var offset = 0
        while offset < bytes.count {
            let written = Darwin.write(descriptor, base.advanced(by: offset), bytes.count - offset)
            if written < 0 {
                if errno == EINTR { continue }
                return false
            }
            offset += written
        }
        return true
    }

    private static func hex<D: Sequence>(_ digest: D) -> String where D.Element == UInt8 {
        let digits = Array("0123456789abcdef".utf8)
        var out: [UInt8] = []
        for byte in digest {
            out.append(digits[Int(byte >> 4)])
            out.append(digits[Int(byte & 0x0F)])
        }
        return String(decoding: out, as: UTF8.self)
    }

    /// Unpacks the staged, PROVEN archive into the stage and checks what came out; `nil` when it
    /// could not be unpacked or holds anything but the app.
    static func unpackAndInspect(stage: String, zip: String) -> UpdateBundleFacts? {
        let unpacked = stage + "/" + HelperUpdate.unpackedName
        guard mkdir(unpacked, 0o700) == 0 else { return nil }
        let run = Runner.run("/usr/bin/ditto", ["-x", "-k", zip, unpacked], timeout: HelperUpdate.unpackLimit)
        guard run.succeeded, let names = try? FileManager.default.contentsOfDirectory(atPath: unpacked),
              HelperUpdate.unpackedIsOneApp(names.sorted()) else { return nil }
        return inspect(app: unpacked + "/" + HelperUpdate.appName)
    }

    /// The installer's checks of a bundle, fact by fact (`scripts/install.sh.in`, root_part):
    /// the app, its program, the helper and the update script there (no links); both signatures
    /// verify; the identifiers, the hardened runtime and the entitlements as codesign reads them.
    /// codesign reads signatures; nothing of the bundle is run.
    static func inspect(app: String) -> UpdateBundleFacts {
        let helper = app + "/" + HelperNames.bundledHelper
        var facts = UpdateBundleFacts(appIsBundle: isKind(app, S_IFDIR), executableIsFile: isKind(app + "/Contents/MacOS/zonecloak", S_IFREG),
                                      helperIsFile: isKind(helper, S_IFREG), scriptIsFile: isKind(app + "/" + HelperUpdate.bundledScript, S_IFREG),
                                      appVerified: false, helperVerified: false, bundleIdentifier: nil, version: nil, minimumSystem: nil,
                                      appSigning: nil, helperSigning: nil, appSigningIdentifier: nil, helperSigningIdentifier: nil,
                                      appEntitlements: nil, helperEntitlements: nil)
        guard facts.appIsBundle, facts.executableIsFile, facts.helperIsFile, facts.scriptIsFile else { return facts }
        let limit = HelperUpdate.codesignLimit
        facts.appVerified = Runner.run("/usr/bin/codesign", ["--verify", "--strict", "--deep", app], timeout: limit).succeeded
        facts.helperVerified = Runner.run("/usr/bin/codesign", ["--verify", "--strict", helper], timeout: limit).succeeded
        let info = HelperUpdate.info(readOpened(app + "/Contents/Info.plist", maxBytes: BundleInfo.maxInfoBytes)?.data)
        facts.bundleIdentifier = info.identifier
        facts.version = info.version
        facts.minimumSystem = info.minimumSystem
        let appSignature = Runner.run("/usr/bin/codesign", ["-dvvv", app], timeout: limit)
        let helperSignature = Runner.run("/usr/bin/codesign", ["-dvvv", helper], timeout: limit)
        // codesign -d prints to standard error: both streams are read, as the self-test reads them.
        let appText = appSignature.output + "\n" + appSignature.errors
        let helperText = helperSignature.output + "\n" + helperSignature.errors
        facts.appSigning = appSignature.succeeded ? CodesignParse.facts(appText) : nil
        facts.helperSigning = helperSignature.succeeded ? CodesignParse.facts(helperText) : nil
        facts.appSigningIdentifier = appSignature.succeeded ? CodesignParse.identifier(appText) : nil
        facts.helperSigningIdentifier = helperSignature.succeeded ? CodesignParse.identifier(helperText) : nil
        let appEntitlements = Runner.run("/usr/bin/codesign", ["-d", "--entitlements", "-", "--xml", app], timeout: limit)
        let helperEntitlements = Runner.run("/usr/bin/codesign", ["-d", "--entitlements", "-", "--xml", helper], timeout: limit)
        facts.appEntitlements = appEntitlements.succeeded ? CodesignParse.entitlementKeys(Data(appEntitlements.output.utf8)) : nil
        facts.helperEntitlements = helperEntitlements.succeeded ? CodesignParse.entitlementKeys(Data(helperEntitlements.output.utf8)) : nil
        return facts
    }

    /// `ZCVersion` of the installed app, from an Info.plist that only root can have written
    /// (`HelperUpdate.installedVersion`); `nil` otherwise.
    static func installedVersion() -> String? {
        guard let read = readOpened(HelperUpdate.installedInfo, maxBytes: BundleInfo.maxInfoBytes) else { return nil }
        // The app and its Contents as lstat sees them: a link is a link, never what it names.
        let contents = (HelperUpdate.installedInfo as NSString).deletingLastPathComponent
        let app = (contents as NSString).deletingLastPathComponent
        var folders: [(ownerUID: UInt32, mode: UInt32, isFolder: Bool)] = []
        for path in [app, contents] {
            var info = Darwin.stat()
            guard lstat(path, &info) == 0 else { return nil }
            folders.append((info.st_uid, UInt32(info.st_mode), (info.st_mode & S_IFMT) == S_IFDIR))
        }
        // Read again after the folders: Info.plist must still be the file that was read.
        var again = Darwin.stat()
        guard lstat(HelperUpdate.installedInfo, &again) == 0, again.st_ino == read.info.st_ino, again.st_dev == read.info.st_dev else { return nil }
        return HelperUpdate.installedVersion(info: read.data, ownerUID: read.info.st_uid, mode: UInt32(read.info.st_mode),
                                             isRegularFile: (read.info.st_mode & S_IFMT) == S_IFREG,
                                             linkCount: UInt64(read.info.st_nlink), folders: folders)
    }

    /// A file opened without following a final link, with what `fstat` said of it; its bytes when
    /// it is a regular file within `maxBytes`.
    static func readOpened(_ path: String, maxBytes: Int) -> (data: Data?, info: Darwin.stat)? {
        let descriptor = open(path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        guard descriptor >= 0 else { return nil }
        defer { close(descriptor) }
        var info = Darwin.stat()
        guard fstat(descriptor, &info) == 0 else { return nil }
        guard (info.st_mode & S_IFMT) == S_IFREG, info.st_size <= off_t(maxBytes) else { return (nil, info) }
        return (RootFiles.readAll(descriptor, limit: maxBytes), info)
    }

    /// Whether a path is of this kind as `lstat` sees it (a link is a link, never what it names).
    static func isKind(_ path: String, _ kind: mode_t) -> Bool {
        var info = Darwin.stat()
        return lstat(path, &info) == 0 && (info.st_mode & S_IFMT) == kind
    }

    // MARK: Removing

    /// Removes one stage: only a folder of root's, no link, directly in the update folder and named
    /// as a stage. FileManager removes a link inside it as a link, never what it names.
    static func removeStage(_ path: String) {
        let name = (path as NSString).lastPathComponent
        guard path == HelperUpdate.stageDirectory + "/" + name, HelperUpdate.isStageName(name), RootFiles.isRootDirectory(path) else { return }
        try? FileManager.default.removeItem(atPath: path)
    }

    /// Every stage and the last job's definition; the job's log stays for whoever looks into an
    /// update that failed.
    static func removeStages() {
        guard RootFiles.isRootDirectory(HelperUpdate.stageDirectory) else { return }
        let names = (try? FileManager.default.contentsOfDirectory(atPath: HelperUpdate.stageDirectory)) ?? []
        for name in names where HelperUpdate.isStageName(name) {
            removeStage(HelperUpdate.stageDirectory + "/" + name)
        }
        unlink(HelperUpdate.jobFile)
    }
}
