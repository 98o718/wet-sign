"""Run on macOS after ./build.sh with Python 3 and OpenSSL on PATH."""
import datetime
import hashlib
import os
from pathlib import Path
import plistlib
import struct
import subprocess
import sys
import tempfile
import zipfile

root = Path(__file__).resolve().parents[1]
engine = root / "build/Wet Sign.app/Contents/MacOS/zsign"
groups = "com.apple.security.application-groups"
app = Path("Payload/Test.app")
widget = app / "PlugIns/Widget.appex"
share = app / "PlugIns/Share.appex"


def run(*args, data=b""):
    return subprocess.run(args, input=data, stdout=subprocess.PIPE, check=True).stdout


def profile(name, pattern, allowed, days=30, team="TESTTEAM"):
    contents = plistlib.dumps({
        "ApplicationIdentifierPrefix": [team], "TeamIdentifier": [team],
        "ExpirationDate": datetime.datetime.now(datetime.timezone.utc).replace(tzinfo=None)
                          + datetime.timedelta(days=days),
        "Entitlements": {"application-identifier": team + "." + pattern, groups: allowed},
    })
    run("openssl", "smime", "-sign", "-binary", "-nodetach", "-outform", "DER",
        "-signer", "ca.pem", "-inkey", "ca.key", "-out", name, data=contents)


def component(path, suffix, requested):
    path.mkdir(parents=True, exist_ok=True)
    (path / "Info.plist").write_bytes(plistlib.dumps({
        "CFBundleIdentifier": "old.app" + suffix,
        "CFBundleExecutable": "Test", "CFBundleVersion": "1",
        "CFBundlePackageType": "XPC!" if suffix else "APPL",
    }))
    run("xcrun", "--sdk", "iphoneos", "clang", "-target", "arm64-apple-ios16.0",
        "-x", "c", "-", "-o", path / "Test", data=b"int main(void){return 0;}")
    Path("groups.plist").write_bytes(plistlib.dumps({groups: requested}))
    run("codesign", "--force", "-s", "-", "--entitlements", "groups.plist", path / "Test")


def blob(data, magic):
    # The fixture is a single arm64 slice with one embedded signature.
    offset = data.index(struct.pack(">I", magic))
    length = struct.unpack_from(">I", data, offset + 4)[0]
    return data[offset:offset + length]


def check(path, suffix, name, expected):
    assert (path / "embedded.mobileprovision").read_bytes() == Path(name).read_bytes()
    data = (path / "Test").read_bytes()
    xml = blob(data, 0xfade7171)
    der = blob(data, 0xfade7172)
    directory = blob(data, 0xfade0c02)
    for slot in (xml, der):
        assert hashlib.sha256(slot).digest() in directory
    # Compare against Apple's encoder without trusting the ephemeral CA.
    Path("copy").write_bytes(data)
    Path("ent.plist").write_bytes(xml[8:])
    run("codesign", "--force", "-s", "-", "--entitlements", "ent.plist", "copy")
    assert der == blob(Path("copy").read_bytes(), 0xfade7172)
    signed = plistlib.loads(xml[8:])
    assert signed["application-identifier"] == "TESTTEAM.new.app" + suffix
    if expected is None:
        assert groups not in signed
    else:
        assert signed[groups] == expected


# Optional argument: the embedded engine built with build-engine.sh macosx.
library = Path(sys.argv[1]).resolve() if len(sys.argv) > 1 else None
with tempfile.TemporaryDirectory() as temp:
    os.chdir(temp)
    Path("main.swift").write_text("""
import Foundation
func url(_ path: String) -> URL { URL(fileURLWithPath: path) }
func file(_ path: String) throws -> CredentialFile {
    CredentialFile(name: path, contents: try Data(contentsOf: url(path)))
}
do {
    var credentials = SigningCredentials()
    credentials.certificate = try file("identity.p12")
    let removeGroups = CommandLine.arguments[2] == "--filter"
    for name in CommandLine.arguments.dropFirst(removeGroups ? 3 : 2) { try credentials.addProfile(file(name)) }
    #if EMBEDDED
    let work = url(UUID().uuidString)
    try FileManager.default.createDirectory(at: work, withIntermediateDirectories: false)
    let profiles = try credentials.stageProfiles(for: "new.app", in: work)
    var failed = [CChar](repeating: 0, count: 256)
    let result = wet_sign_run(url("input.ipa").path, url("identity.p12").path, profiles.count, "",
                              "new.app", work.path, url("output.ipa").path, removeGroups ? 1 : 0, &failed, failed.count)
    if result == 7 { throw ProfileError.missing(String(cString: failed)) }
    if result == 8 { throw ProfileError.groups(String(cString: failed)) }
    precondition(result == 0)
    #else
    try SigningRunner.sign(SigningRequest(engine: url(CommandLine.arguments[1]), ipa: url("input.ipa"),
        credentials: credentials, bundleID: BundleID("new.app"), originalBundleID: "old.app",
        output: url("output.ipa"), removeUnsupportedAppGroups: removeGroups))
    #endif
} catch {
    print(error.localizedDescription)
    exit(1)
}
""")
    flags = ["-DEMBEDDED", "-import-objc-header", root / "iOS/Bridge/WetSignEngine.h",
             library, "-lc++"] if library else []
    run("swiftc", *flags, "-module-cache-path", "modules", "main.swift",
        *(root / "Sources/WetSign" / (name + ".swift")
          for name in ["SigningRunner", "CredentialKeychain", "BundleID"]), "-o", "sign")
    for name in ["ca", "leaf"]:
        run("openssl", "req", "-new", "-newkey", "rsa:2048", "-nodes", "-subj", "/CN=" + name,
            "-keyout", name + ".key", "-out", name + ".csr", "-quiet")
    run("openssl", "x509", "-req", "-in", "ca.csr", "-signkey", "ca.key", "-out", "ca.pem")
    run("openssl", "x509", "-req", "-in", "leaf.csr", "-CA", "ca.pem", "-CAkey", "ca.key",
        "-CAcreateserial", "-out", "leaf.pem")
    run("openssl", "pkcs12", "-export", "-in", "leaf.pem", "-inkey", "leaf.key",
        "-certfile", "ca.pem", "-passout", "pass:", "-out", "identity.p12")
    shared = ["group.shared"]
    main = shared + ["group.private"]
    component(app, "", main)
    component(widget, ".widget", shared)
    component(share, ".share", ["group.private"])
    with zipfile.ZipFile("input.ipa", "w") as archive:
        for item in app.rglob("*"):
            if item.is_file():
                archive.write(item)
    profile("host", "new.app", main + ["group.extra"])
    profile("extension", "new.app.widget", shared + ["group.extra"])
    profile("share", "new.app.share", ["group.private"])
    profile("host-denied", "new.app", shared)
    profile("narrow", "new.app.*", main)
    profile("denied", "new.app.widget", ["group.other"])
    profile("wild", "new.*", main)
    profile("expired", "new.app.widget", shared, days=-1)
    profile("other", "new.app.widget", shared, team="OTHER")
    failures = [
        (["host", "share", "expired", "other"], b"provisioning profile", b"new.app.widget"),
        (["host", "share", "denied"], b"App Groups", b"new.app.widget"),
        (["host-denied", "share", "extension"], b"App Groups", b"new.app."),
    ]
    for candidates, expected, identifier in failures:
        failure = subprocess.run(["./sign", engine, *candidates], stdout=subprocess.PIPE)
        assert failure.returncode and expected in failure.stdout and identifier in failure.stdout, failure.stdout
        assert not Path("output.ipa").exists()
    cases = [
        (["wild"], "wild", "wild", "wild"),
        (["wild", "narrow", "host"], "host", "narrow", "narrow"),
        (["extension", "host", "wild", "share"], "host", "extension", "share"),
        (["extension", "host", "share"], "host", "extension", "share"),
    ]
    for candidates, host, child, sharing in cases:
        run("./sign", engine, *candidates)
        with zipfile.ZipFile("output.ipa") as archive:
            archive.extractall()
        check(app, "", host, main)
        check(widget, ".widget", child, shared)
        check(share, ".share", sharing, ["group.private"])
    run("./sign", engine, "--filter", "host-denied", "denied", "share")
    with zipfile.ZipFile("output.ipa") as archive:
        archive.extractall()
    check(app, "", "host-denied", shared)
    check(widget, ".widget", "denied", None)
    check(share, ".share", "share", ["group.private"])
    print("Extension profiles and App Groups passed")
