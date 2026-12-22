import http.server, os, sys
R=sys.argv[1]
class H(http.server.SimpleHTTPRequestHandler):
    def __init__(s,*a,**k): super().__init__(*a,directory=R,**k)
    def do_PUT(s):
        n=os.path.basename(s.path); l=int(s.headers.get('Content-Length',0))
        open(os.path.join(R,'up',n),'wb').write(s.rfile.read(l)); s.send_response(201); s.end_headers()
http.server.ThreadingHTTPServer(('0.0.0.0',8765),H).serve_forever()
