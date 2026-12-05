// Synthetic stand-in based on observed requests, not an official provider mock.
// No real credentials, student records, video playback or progress writes.
const http = require('http');
const origin = 'https://lms.handong.edu';

http.createServer(async (req, res) => {
  const url = new URL(req.url, 'http://localhost');
  const path = url.pathname;
  const cookie = req.headers.cookie || '';
  function send(status, body, headers = {}) {
    res.writeHead(status, { 'Content-Type': 'application/json', ...headers });
    res.end(typeof body === 'string' ? body : JSON.stringify(body));
  }
  const match = path.match(/^\/api\/v1\/courses\/(7|8)\/(.*)$/);
  if (match) {
    if (req.headers.authorization !== 'Bearer synthetic-canvas') return send(401, {});
    const course = match[1];
    if (match[2] === 'modules') return send(200, [{ id: 9 }]);
    if (match[2] === 'modules/9/items') return send(200, [1, 2].map(id => ({
      id, type: 'ExternalTool', content_id: 45,
      external_url: `${origin}/learningx/lti/lecture_attendance/items/view/${100 + id}`,
    })));
    if (match[2] === 'external_tools/sessionless_launch') {
      const nonce = `${course}-${Date.now()}-${Math.random()}`;
      await pm.state.set(`learningx:launch:${nonce}`, { course, target: url.searchParams.get('url') });
      return send(200, { url: `${origin}/courses/${course}/external_tools/sessionless_launch?verifier=${nonce}` },
        { 'Set-Cookie': `launch_session=${nonce}; Path=/; Secure` });
    }
  }
  if (/^\/courses\/(7|8)\/external_tools\/sessionless_launch$/.test(path)) {
    const nonce = url.searchParams.get('verifier');
    const launch = await pm.state.get(`learningx:launch:${nonce}`);
    if (!launch || !cookie.includes(`launch_session=${nonce}`)) return send(404, {});
    await pm.state.set(`learningx:form:${nonce}`, launch);
    await pm.state.set(`learningx:launch:${nonce}`, null);
    return send(200, `<form id="tool_form" method="POST" action="${launch.target}">
      <input type="hidden" name="custom_canvas_course_id" value="${launch.course}">
      <input type="hidden" name="oauth_nonce" value="${nonce}">
      <input type="hidden" name="oauth_signature" value="synthetic+/=">
      <input type="hidden" name="oauth_timestamp" value="123">
      <input type="hidden" name="context_title" value="테스트 &amp; 과목">
    </form>`, { 'Content-Type': 'text/html', 'Set-Cookie': `lti_session=${nonce}; Path=/learningx; Secure` });
  }
  if (req.method === 'POST' && /^\/learningx\/lti\/lecture_attendance\/items\/view\/10[12]$/.test(path)) {
    const raw = req.body;
    const fields = typeof raw === 'string' || Buffer.isBuffer(raw)
      ? Object.fromEntries(new URLSearchParams(raw.toString())) : raw || {};
    const nonce = fields.oauth_nonce;
    const launch = await pm.state.get(`learningx:form:${nonce}`);
    if (!launch || !cookie.includes(`launch_session=${nonce}`) || !cookie.includes(`lti_session=${nonce}`) ||
        req.headers.authorization || req.headers.origin !== origin || !req.headers.referer ||
        fields.context_title !== '테스트 & 과목' || fields.oauth_signature !== 'synthetic+/=') {
      return send(500, '<html>Invalid synthetic launch</html>', { 'Content-Type': 'text/html' });
    }
    await pm.state.set(`learningx:form:${nonce}`, null);
    return send(200, '<html>Item Learn</html>', { 'Content-Type': 'text/html',
      'Set-Cookie': `xn_api_token=synthetic-lx-${launch.course}; Path=/learningx; Secure` });
  }
  const detail = path.match(/^\/learningx\/api\/v1\/courses\/(7|8)\/attendance_items\/(10[12])$/);
  if (detail) {
    const course = Number(detail[1]), id = Number(detail[2]);
    if (req.headers.authorization !== `Bearer synthetic-lx-${course}`) return send(400, {});
    if (course === 8 && id === 101) return send(500, '<html>Upstream error</html>', { 'Content-Type': 'text/html' });
    return send(200, { item_id: id, course_id: course, title: '합성 강의', description: '',
      due_at: '2026-10-29T14:59:59Z', week_position: 8, attendance_data: { completed: id === 102 } });
  }
  return send(501, { error: 'Not modeled by this fixture' });
}).listen(process.env.PORT || 4900);
