import socket,time,sys
n,b,gap=int(sys.argv[1]),int(sys.argv[2]),float(sys.argv[3])
s=socket.socket(socket.AF_INET,socket.SOCK_DGRAM); s.setsockopt(socket.SOL_SOCKET,socket.SO_SNDBUF,4<<20)
d=b'x'*1400; t=0
for i in range(n):
    for j in range(b): s.sendto(d,('192.168.1.177',9)); t+=1
    time.sleep(gap)
print('sent',t)
