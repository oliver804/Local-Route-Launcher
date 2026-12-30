"""Deliberately skips ProxyBridge and native clients. Test the SOCKS to GOST adapter alone."""
import asyncio as a
import ipaddress
import socket
import sys
import relay

async def handshake(label, port, cmd, host, dst_port):
    r,w = await a.open_connection(relay.LOOP,port)
    try:
        w.write(bytes([5,2,0,2]))
        assert await r.readexactly(2)==bytes([5,2])
        password = relay.auth[label]
        w.write(bytes([1,len(label)])+label.encode()+bytes([len(password)])+password)
        assert await r.readexactly(2)==bytes([1,0])
        w.write(bytes([5,cmd,0,1])+ipaddress.ip_address(host).packed+dst_port.to_bytes(2, 'big'))
        status = await r.readexactly(10)
        return r,w,status
    except BaseException:
        w.close()
        raise
