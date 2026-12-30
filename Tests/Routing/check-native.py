"""Smoke test the packaged Swift adapter without registering a network extension."""
import asyncio as a
import json
import sys
import check
import relay

async def dns_check(label,port,seen,streams):
    r,w,status=await check.handshake(label,port,3,'0.0.0.0',0)
    assert status[:8]==relay.reply
    streams.append((r,w))
    udp_port=int.from_bytes(status[8:], 'big')
    q=bytes.fromhex('345601000001000000000000')+b'\x04test\x07invalid\x00\x00\x01\x00\x01'
    before=len(seen)
    with check.socket.socket(check.socket.AF_INET,check.socket.SOCK_DGRAM) as sock:
        def send(n):
            sock.sendto(bytes([0,0,0,1,192,0,2,1])+n.to_bytes(2, 'big')+q,(relay.LOOP,udp_port))
        send(443)
        await a.sleep(.3)
        assert len(seen)==before,seen
        send(53)
        for _ in range(60):
            if len(seen)>before:break
            await a.sleep(.1)
        assert len(seen)>before and all(b'8.8.8.8:443' in x for x in seen[before:]),seen
    print('PASS:',label,'DNS via configured proxy, UDP 443 ignored')

async def main():
    seen = []
    closed = a.Event()
    async def mock(r,w):
        line = (await r.readuntil(b'\r\n\r\n')).split(b'\r\n')[0]
        seen.append(line)
        if b'8.8.8.8' in line:
            w.write(b'HTTP/1.1 403 Blocked\r\n\r\n')
            await w.drain()
            w.close()
            return
        w.write(b'HTTP/1.1 200 OK\r\n\r\nfirst')
        try:
            while data:=await r.read(65536):
                w.write(data)
                await w.drain()
        except ConnectionError: pass
        finally:
            w.close()
            if proc.stdin.is_closing(): closed.set()
    server = await a.start_server(mock,relay.LOOP,0)
    proc = await a.create_subprocess_exec(sys.argv[1],str(server.sockets[0].getsockname()[1]),
            stdin=a.subprocess.PIPE,stdout=a.subprocess.PIPE)
    async with server:
        try:
            config=json.loads(await proc.stdout.readline())
            assert config['dnsEnabled'] is False and config['trafficLoggingEnabled'] is False
            assert [r['action'] for r in config['proxyRules']]==['gemini','gemini','muse','muse']
            for p in config['proxyConfigs']:
                assert p['host']==relay.LOOP and not p['sendDomain']
                relay.auth[p['id']]=p['password'].encode()
            port=p['port']
            streams=[]
            for label in ('gemini','muse'):
                r,w,status=await check.handshake(label,port,1,'203.0.113.7',443)
                assert status==relay.reply+bytes(2)
                msg=bytes(range(256))*1024
                w.write(msg)
                assert await r.readexactly(len(msg)+5)==b'first'+msg
                streams.append((r,w))
            assert seen==[b'CONNECT 203.0.113.7:443 HTTP/1.1']*2
            print('PASS: local CONNECT, both targets, preserved initial bytes, 256 KiB per target')
            for label in ('muse','gemini'):
                await dns_check(label,port,seen,streams)
            proc.stdin.close()
            stats=(await proc.stdout.readline()).decode().split()
            assert stats[:2]==['1','1'],stats
            assert await proc.wait()==0
            for reader,writer in streams:
                try: assert not await reader.read(1)
                except ConnectionError: pass
                writer.close()
            await closed.wait()
            print('PASS: stop closed TCP and UDP control sockets')
        finally:
            if proc.returncode is None:
                proc.stdin.close()
                await proc.wait()
if __name__=='__main__': a.run(a.wait_for(main(),25))
