import http from 'node:http';
import dgram from 'node:dgram';
import { randomBytes, randomUUID } from 'node:crypto';

const port = Number(process.env.PORT || 8080);
const trace = process.env.TRACE_ENABLED === 'true' ? dgram.createSocket('udp4') : null;
trace?.on('error', () => console.warn('Trace collector unavailable'));

const server = http.createServer((req, res) => {
  const start = Date.now() / 1000;
  const path = req.url.split('?')[0];
  const id = randomUUID();
  const health = path === '/health';
  const status = !['GET', 'HEAD'].includes(req.method) ? 405 : health || path === '/' ? 200 : 404;
  const body = status !== 200 ? {error: http.STATUS_CODES[status]} :
    health ? {status:'ok'} : {service:'CloudWalker', requestId:id};
  res.writeHead(status, {'Content-Type':'application/json', 'Cache-Control':'no-store', 'X-Request-Id':id});
  res.end(JSON.stringify(body));
  if (health) return;
  console.log(JSON.stringify({id, status, method:req.method, elapsedMs:Date.now()-start*1000}));
  if (trace) {
    const segment = {
      name:'CloudWalker', id:randomBytes(8).toString('hex'),
      trace_id:['1',Math.floor(start).toString(16),randomBytes(12).toString('hex')].join('-'),
      start_time:start, end_time:Date.now()/1000,
      http:{request:{method:req.method},response:{status}}, annotations:{request_id:id}
    };
    trace.send('{"format":"json","version":1}\n'+JSON.stringify(segment), 2000, '127.0.0.1');
  }
});
server.listen(port, '0.0.0.0');
process.on('SIGTERM', () => server.close(() => trace?.close()));
