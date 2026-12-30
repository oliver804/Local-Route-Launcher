"""Loopback-only regression. Stub CLI reads one profile, never loads a network extension."""
import asyncio as a
import json
from pathlib import Path
import sys
import tempfile
import check
import relay


async def run(work):
    helper = work / 'fixture'
    helper.write_text(f"""#!{sys.executable}
import json, os, signal, sys
assert sys.argv[1:] == ['--cli','--profile','-','--verbose','0']
profile = json.load(sys.stdin)
with open(__file__ + '.log','a') as f:
    print(json.dumps([os.getpid(),profile]),file=f)
print('Profile test: 2 proxies, 4 rules applied')
print('Redirecting traffic.',flush=True)
signal.signal(signal.SIGTERM, lambda *_: sys.exit(0))
signal.pause()
""")
    helper.chmod(0o700)
    log = work / 'fixture.log'
    seen = []
    dns = []
    streams = []
    async def upstream(r, w, tag):
        try:
            first = await r.readexactly(1)
            if first == b'\x16':
                seen.append((tag,'tls'))
                return  # no certificate, TLS must fail without HTTP fallback
            request = first + await r.readuntil(b'\r\n\r\n')
            if b'8.8.8.8:443' in request:
                dns.append(tag)
            else:
                seen.append((tag, request.split(b'\r\n')[0]))
            if tag == 'deny' or b'8.8.8.8' in request:
                w.write(b'HTTP/1.1 403 Blocked\r\n\r\n')
                await w.drain()
                return
            w.write(b'HTTP/1.1 200 OK\r\n\r\n' + tag.encode())
            while data := await r.read(4096):
                w.write(data)
                await w.drain()
        except (ConnectionError, a.IncompleteReadError):
            pass
        finally:
            w.close()

    servers = {tag: await a.start_server(lambda r,w,t=tag: upstream(r,w,t), relay.LOOP, 0)
               for tag in ['local','remote','new','deny']}
    ports = {tag: str(s.sockets[0].getsockname()[1]) for tag,s in servers.items()}
    proc = await a.create_subprocess_exec(sys.argv[1], '--switch', str(helper),
                                          stdin=a.subprocess.PIPE, stdout=a.subprocess.PIPE)
    async def action(label, tag, extra=''):
        proc.stdin.write(f'{label} {ports.get(tag,tag)} {extra}\n'.encode())
        assert await proc.stdout.readline() == b'ok\n', (label,tag)

    async def connect(label, tag):
        r,w,status = await check.handshake(label, listeners[label], 1, '203.0.113.7', 443)
        streams.append((r,w))
        if tag is None:
            assert status == bytes([5,5,0,1,0,0,0,0,0,0])
            assert await r.read(1) == b""
            return
        assert status == relay.reply + bytes(2)
        assert await r.readexactly(len(tag)) == tag.encode()
        return r,w

    async def query(label, expected):
        r,w,reply = await check.handshake(label, listeners[label], 3, '0.0.0.0', 0)
        assert reply[:8] == relay.reply
        streams.append((r,w))
        count = len(dns)
        message = bytes.fromhex('00000001c00002010035 345601000001000000000000 047465737407696e76616c69640000010001')
        with check.socket.socket(check.socket.AF_INET,check.socket.SOCK_DGRAM) as sock:
            sock.sendto(message, (relay.LOOP, int.from_bytes(reply[8:], 'big')))
            for _ in range(60):
                if len(dns) > count:
                    break
                await a.sleep(.1)
        assert dns[count:] and set(dns[count:]) == {expected}, dns
        return r,w

    async def ping(pair):
        r,w = pair
        data = bytes(range(256))*8
        w.write(data)
        assert await r.readexactly(len(data)) == data

    async def blocked(label):
        try:
            r,w = await a.open_connection(relay.LOOP, listeners[label])
            w.write(bytes([5,1,2]))
            assert not await r.read(2)
            w.close()
        except ConnectionError:
            pass

    async def closed(pair):
        try:
            assert not await pair[0].read(1)
        except ConnectionError:
            pass

    try:
        await action('muse','local')
        pid,profile = json.loads(log.read_text())
        configs = profile['proxyConfigs']
        listeners = {p['id']: p['port'] for p in configs}
        assert len(set(listeners.values())) == 2
        assert len({p['password'] for p in configs}) == 2
        for p in configs:
            assert p['type'] == 'socks5' and p['host'] == relay.LOOP
            relay.auth[p['id']] = p['password'].encode()
        rules = profile['proxyRules']
        assert len(rules) == 4 and not profile['dnsEnabled']
        for label in ('gemini','muse'):
            assert {r['protocol'] for r in rules if r['enabled'] and r['action'] == label
                    and r['processNames'] == relay.TARGETS[label]} == {'TCP','UDP'}
        m = await connect('muse','local')
        await blocked('gemini')
        await action('gemini','remote','moved')
        await blocked('gemini')
        await ping(m)
        await action('gemini','remote')
        g = await connect('gemini','remote')
        await ping(m)
        old_dns = await query('muse','local')
        g_dns = await query('gemini','remote')
        await action('muse','stop')
        await closed(old_dns)
        await closed(m)
        await blocked('muse')
        await ping(g)
        await action('muse','new')
        m = await connect('muse','new')
        await query('muse','new')
        print('PASS: DNS uses separate per-app upstreams, including after reassignment')
        await ping(g)
        await action('gemini','stop')
        await closed(g)
        await closed(g_dns)
        await blocked('gemini')
        await ping(m)
        dest = b'CONNECT 203.0.113.7:443 HTTP/1.1'
        assert seen == [('local',dest),('remote',dest),('new',dest)], seen
        print('PASS: correct authenticated ports, bidirectional stop/start, changed proxy, stale path rejected')
        for mode in ('','tls'):
            await action('gemini','deny',mode)
            await connect('gemini',None)
            await action('gemini','stop')
            await ping(m)
        assert seen[3] == ('deny',dest) and seen[4:] and all(x==('deny','tls') for x in seen[4:]),seen
        print('PASS: HTTP refusal and TLS failure returned SOCKS errors, other connection remained live')
        await action('gemini','deny')
        for _ in range(10):
            await connect('gemini', None)
        await action('gemini','stop')
        await ping(m)
        assert seen[-10:] == [('deny',dest)]*10
        for _ in range(20):
            await action('gemini','remote')
            await ping(m)
            g = await connect('gemini','remote')
            await action('gemini','stop')
            await closed(g)
            await ping(m)
        assert json.loads(log.read_text()) == [pid,profile]
        assert seen[-20:] == [('remote',dest)]*20
        await action('muse','finish')
        await closed(m)
        for port in listeners.values():
            try:
                await a.open_connection(relay.LOOP,port)
                raise AssertionError('listener still active')
            except ConnectionRefusedError:
                pass
        print('PASS: 20 additional cycles, single profile/CLI, continuous Muse connection, last exit cleaned up')
        await action('gemini','remote')
        entries = log.read_text().splitlines()
        assert len(entries) == 2
        _,fresh = json.loads(entries[-1])
        for p in fresh['proxyConfigs']:
            assert relay.auth[p['id']] != p['password'].encode()
            relay.auth[p['id']] = p['password'].encode()
            listeners[p['id']] = p['port']
        g = await connect('gemini','remote')
        await ping(g)
        await action('gemini','finish')
        await closed(g)
        print('PASS: new session starting with Gemini uses fresh credentials')
    finally:
        proc.stdin.close()
        for _,w in streams:
            w.close()
        for server in servers.values():
            server.close()
        assert await proc.wait() == 0


if __name__ == '__main__':
    with tempfile.TemporaryDirectory(dir=Path(sys.argv[1]).resolve().parent) as folder:
        a.run(a.wait_for(run(Path(folder)), 45))
