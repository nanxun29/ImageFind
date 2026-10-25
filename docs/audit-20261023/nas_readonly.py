"""Low-frequency allowlisted reads; credentials and cookies stay in memory."""
import getpass
import http.cookiejar
import json
import time
import urllib.error
import urllib.request
from pathlib import Path

base = 'http://192.168.5.100:8765'
jar = http.cookiejar.CookieJar()
opener = urllib.request.build_opener(urllib.request.ProxyHandler({}), urllib.request.HTTPCookieProcessor(jar))
password = getpass.getpass('NAS password (not recorded): ')
request = urllib.request.Request(base + '/api/v1/auth/login', data=json.dumps({'password': password, 'remember_device': False}).encode(), headers={'Content-Type': 'application/json'}, method='POST')
del password
with opener.open(request, timeout=15) as response:
    login = json.load(response)
del request
summary = {'scope': 'one login, allowlisted GET requests, logout; no media names, IDs, URLs, tokens, or response bodies retained', 'login_ok': bool(login.get('authenticated')), 'cookie_flags': [{'secure': c.secure, 'httponly': c.has_nonstandard_attr('HttpOnly')} for c in jar], 'reads': []}
try:
    for path in ['/api/v1/auth/me','/api/v1/sources','/api/v1/videos?limit=24','/api/v1/collections','/api/v1/tag-groups']:
        started = time.perf_counter()
        try:
            with opener.open(base + path, timeout=15) as response:
                payload = json.load(response)
                row = {'path': path, 'status': response.status, 'elapsed_ms': round((time.perf_counter()-started)*1000, 2), 'returned_count': len(payload) if isinstance(payload, list) else None}
                del payload
        except urllib.error.HTTPError as error:
            row = {'path': path, 'status': error.code, 'elapsed_ms': round((time.perf_counter()-started)*1000, 2)}
        summary['reads'].append(row)
        time.sleep(1)
finally:
    request = urllib.request.Request(base + '/api/v1/auth/logout', data=b'{}', headers={'Content-Type': 'application/json','X-CSRF-Token': login['csrf_token']}, method='POST')
    with opener.open(request, timeout=15) as response:
        summary['logout_status'] = response.status
    jar.clear()
Path(__file__).with_name('nas-readonly-results.json').write_text(json.dumps(summary, ensure_ascii=False, indent=2))
print(json.dumps(summary, ensure_ascii=False))
