"""Build the demand-start Windows routing service and its standalone installer."""
import argparse
from hashlib import sha256
from pathlib import Path
import shutil
import subprocess
import tarfile
import zipfile

ROOT = Path(__file__).resolve().parents[1]
CACHE = ROOT / "build" / "dependencies"
BUILD = ROOT / "build" / "windows" / "bridge"
SERVICE = ROOT / "Windows" / "Service"


def dependency(name, url, digest):
    path = CACHE / name
    if not path.exists():
        subprocess.run(["curl.exe" if shutil.which("curl.exe") else "curl",
                        "-fLsS", "--retry", "3", url, "-o", str(path)], check=True)
    if sha256(path.read_bytes()).hexdigest() != digest:
        raise ValueError(f"Unexpected checksum for {name}")
    return path


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("output", type=Path)
    parser.add_argument("--cc", default="gcc")
    parser.add_argument("--windres")
    options = parser.parse_args()
    output = options.output.resolve()
    for directory in (CACHE, BUILD, output):
        directory.mkdir(parents=True, exist_ok=True)

    core = dependency("ProxyBridge-4.4.0-Windows.tar.gz",
                      "https://codeload.github.com/InterceptSuite/ProxyBridge/tar.gz/refs/tags/v4.4.0_Windows",
                      "7c3383bd4750fe6ed999e1474fcfdebf3bf5324b57ef0d4994d90e3bff1e735d")
    driver = dependency("WinDivert-2.2.2-A.zip",
                        "https://github.com/basil00/WinDivert/releases/download/v2.2.2/WinDivert-2.2.2-A.zip",
                        "63cb41763bb4b20f600b6de04e991a9c2be73279e317d4d82f237b150c5f3f15")
    sources = []
    with tarfile.open(core) as archive:
        for entry in archive:
            path = Path(entry.name)
            if not entry.isfile():
                continue
            if path.parts[1:] == ("LICENSE",):
                (output / "ProxyBridge-LICENSE.txt").write_bytes(archive.extractfile(entry).read())
            if path.parts[1:-1] == ("Windows", "src") and path.suffix in (".c", ".h"):
                (BUILD / path.name).write_bytes(archive.extractfile(entry).read())
                if path.suffix == ".c":
                    sources.append(path.name)

    with zipfile.ZipFile(driver) as archive:
        for source, dest in [("LICENSE", output / "WinDivert-LICENSE.txt"),
                             ("include/windivert.h", BUILD / "windivert.h"),
                             ("x64/WinDivert.lib", BUILD / "WinDivert.lib"),
                             ("x64/WinDivert.dll", BUILD / "WinDivert.dll"),
                             ("x64/WinDivert64.sys", BUILD / "WinDivert64.sys")]:
            dest.write_bytes(archive.read("WinDivert-2.2.2-A/" + source))

    # Omit upstream's automatic, persistent firewall exception. Never run its
    # desktop installer or register its background service.
    main_source = BUILD / "ProxyBridge.c"
    text = main_source.read_text(encoding="utf-8")
    text = text[:text.index("// Windows Firewall rule for the relay.")] + text[text.index("PROXYBRIDGE_API BOOL ProxyBridge_Start"):]
    text = text.replace("    g_fw_thread = CreateThread(NULL, 0, fw_ensure_thread, NULL, 0, NULL);", "")
    text = text[:text.index("    if (g_fw_thread != NULL)")] + text[text.index("    // Close every live relay"):]
    if "netsh" in text or "g_fw_thread" in text or not (output / "ProxyBridge-LICENSE.txt").exists():
        raise ValueError("Unexpected ProxyBridge source layout")
    # Propagate the exact driver error to the test UI and refuse to report
    # success if the local relay failed to bind before driver activation.
    index = text.index("        return FALSE;", text.index("DWORD wd_err = GetLastError();"))
    text = text[:index] + "        SetLastError(wd_err);\n" + text[index:]
    index = text.index("    Sleep(500);", text.index("PROXYBRIDGE_API BOOL ProxyBridge_Start"))
    text = text[:index] + """    if (WaitForSingleObject(proxy_thread, 500) != WAIT_TIMEOUT) {
        running = FALSE;
        CloseHandle(proxy_thread);
        proxy_thread = NULL;
        SetLastError(WSAEADDRINUSE);
        return FALSE;
    }
""" + text[index + len("    Sleep(500);"):]
    main_source.write_text(text, encoding="utf-8")
    relay = BUILD / "pb_relay.c"
    code = relay.read_text(encoding="utf-8")
    if code.count("SO_REUSEADDR") != 2:
        raise ValueError("Unexpected TCP relay layout")
    relay.write_text(code.replace("SO_REUSEADDR", "SO_EXCLUSIVEADDRUSE"), encoding="utf-8")
    # Use the GNU/LLVM forms so the MinGW headers don't expand static
    # __forceinline to static extern, or discard thread-local storage.
    for unit in ("pb_internal.h", "pb_rules.c"):
        path = BUILD / unit
        code = path.read_text(encoding="utf-8").replace("__declspec(thread)", "__thread")
        path.write_text(code.replace("static __forceinline", "static inline __attribute__((always_inline))"), encoding="utf-8")
    # Keep identical executable paths in other user sessions out of scope.
    rules = BUILD / "pb_rules.c"
    code = rules.read_text(encoding="utf-8")
    marker = "    RuleAction usable = usable_action(action, proxy_config_id, is_udp);"
    if code.count(marker) != 2:
        raise ValueError("Unexpected IPv4/IPv6 rule checks")
    code = code.replace(marker, "    extern BOOL lrl_owns_process(DWORD);\n"
                      "    if (action != RULE_ACTION_DIRECT && !lrl_owns_process(pid)) return RULE_ACTION_DIRECT;\n" + marker)
    rules.write_text(code, encoding="utf-8")

    flags = [options.cc, "-O2", "-s", "-static", "-D_WIN32_WINNT=0x0A00", "-I.", "-I" + str(SERVICE)]
    subprocess.run([*flags, "-shared", "-DPROXYBRIDGE_EXPORTS", *sorted(sources), str(SERVICE / "owner.c"),
                    "WinDivert.lib", "-lws2_32", "-liphlpapi", "-ladvapi32", "-Wl,--out-implib,bridge.lib",
                    "-o", "ProxyBridgeCore.dll"], cwd=BUILD, check=True)
    flags.extend(["-municode", "-DUNICODE", "-D_UNICODE", "-Wall", "-Werror", "-Wno-unused-parameter"])
    subprocess.run([*flags, str(SERVICE / "engine.c"), "bridge.lib", "-ladvapi32",
                    "-o", "LocalRouteRouting.exe"], cwd=BUILD, check=True)
    # UAC elevates one self-contained installer. It never copies code from
    # adjacent user-writable files into the machine service directory.
    for notice in ("ProxyBridge-LICENSE.txt", "WinDivert-LICENSE.txt"):
        shutil.copyfile(output / notice, BUILD / notice)
    resources = ["LocalRouteRouting.exe", "ProxyBridgeCore.dll", "WinDivert.dll",
                 "WinDivert64.sys", "ProxyBridge-LICENSE.txt", "WinDivert-LICENSE.txt"]
    rc = "".join(f'{i} RCDATA "{file}"\n' for i, file in enumerate(resources, 101))
    icon = ROOT / "build" / "windows" / "Launcher.ico"
    if icon.exists():
        shutil.copyfile(icon, BUILD / "Launcher.ico")
        rc += '1 ICON "Launcher.ico"\n'
    (BUILD / "payload.rc").write_text(rc, encoding="ascii")
    windres = options.windres or ("windres" if not options.cc.endswith("-clang") else options.cc[:-5] + "windres")
    subprocess.run([windres, "-i", "payload.rc", "-O", "coff", "-o", "payload.o"], cwd=BUILD, check=True)
    subprocess.run([*flags, "-mwindows", str(SERVICE / "setup.c"), "payload.o", "-ladvapi32", "-lshell32",
                    "-lole32", "-luuid", "-o", str(output / "RoutingServiceSetup.exe")], cwd=BUILD, check=True)


if __name__ == "__main__":
    main()
