import { useEffect, useState, type FormEvent } from 'react';
import { api } from './api';

type Config = {
  enabled: boolean; name: string; issuer: string; external_url: string;
  client_id: string; groups_claim: string; scopes: string; allowed_subjects: string[];
  allowed_groups: string[]; has_secret?: boolean; callback_url?: string;
};
const defaults: Config = { enabled: false, name: '统一登录', issuer: '', external_url: '',
  client_id: '', groups_claim: 'groups', scopes: 'openid profile email offline_access', allowed_subjects: [], allowed_groups: [] };

function normalizedConfig(value: Partial<Config>): Config {
  const next = { ...defaults };
  for (const key of ['name','issuer','external_url','client_id','groups_claim','scopes'] as const) {
    if (typeof value[key] === 'string') next[key] = value[key];
  }
  next.enabled = value.enabled === true;
  next.allowed_subjects = Array.isArray(value.allowed_subjects) ? value.allowed_subjects.filter(item => typeof item === 'string') : [];
  next.allowed_groups = Array.isArray(value.allowed_groups) ? value.allowed_groups.filter(item => typeof item === 'string') : [];
  next.has_secret = value.has_secret === true;
  return next;
}

export function OidcSettings() {
  const [config, setConfig] = useState<Config>(defaults);
  const [secret, setSecret] = useState('');
  const [clearSecret, setClearSecret] = useState(false);
  const [phase, setPhase] = useState<'loading' | 'ready' | 'saving' | 'error'>('loading');
  const [error, setError] = useState('');
  const [message, setMessage] = useState('');
  async function load() {
    setPhase('loading'); setError('');
    try { setConfig(normalizedConfig(await api<Config>('/auth/oidc/config'))); setPhase('ready'); }
    catch (reason) { setError((reason as Error).message); setPhase('error'); }
  }
  useEffect(() => { void load(); }, []);
  async function save(event: FormEvent) {
    event.preventDefault(); setPhase('saving'); setError(''); setMessage('');
    try {
      const value = await api<Config>('/auth/oidc/config', { method: 'PUT', body: JSON.stringify({
        enabled: config.enabled, name: config.name, issuer: config.issuer, external_url: config.external_url,
        scopes: config.scopes, client_id: config.client_id, client_secret: clearSecret ? "" : secret || null, groups_claim: config.groups_claim,
        allowed_subjects: config.allowed_subjects, allowed_groups: config.allowed_groups,
      }) });
      setConfig(normalizedConfig(value)); setSecret(''); setClearSecret(false); setMessage('统一登录设置已保存'); setPhase('ready');
    } catch (reason) { setError((reason as Error).message); setPhase('ready'); }
  }
  const callback = `${config.external_url.replace(/\/$/, '')}/api/v1/auth/oidc/callback`;
  return <details className="oidc-settings"><summary>统一登录（OIDC）</summary>
    <p className="muted">允许的账号和用户组将拥有本媒体库的管理权限。本地密码登录仍可使用。</p>
    {error && <p className="error" role="alert">{error}</p>}
    {phase === 'loading' ? <p role="status">正在读取统一登录设置…</p> : phase === 'error' ?
      <button className="secondary" onClick={() => void load()}>重试</button> :
      <form onSubmit={save}>
        <fieldset disabled={phase === 'saving'}>
          <label className="remember-device"><input type="checkbox" checked={config.enabled}
            onChange={e => setConfig({ ...config, enabled: e.target.checked })} />启用统一登录</label>
          {(['name', 'issuer', 'external_url', 'client_id', 'groups_claim', 'scopes'] as const).map(key =>
            <label className="field" key={key}>{({ name: '登录按钮名称', issuer: 'Issuer 地址',
              external_url: 'ImageFind 外部访问地址', client_id: 'Client ID', groups_claim: '用户组声明字段', scopes: '授权范围（必须包含 openid）' })[key]}
              <input required={config.enabled} value={config[key]} type={key === 'issuer' || key === 'external_url' ? 'url' : 'text'}
                onChange={e => setConfig({ ...config, [key]: e.target.value })} /></label>)}
          <label className="field">Client Secret<input type="password" autoComplete="new-password" value={secret}
            placeholder={config.has_secret ? '已保存，留空保持原值' : '公共客户端可留空'} onChange={e => setSecret(e.target.value)} /></label>
          {config.has_secret && <label className="remember-device"><input type="checkbox" checked={clearSecret}
            onChange={e => setClearSecret(e.target.checked)} />清除已保存的 Client Secret</label>}
          <label className="field">允许的账号 sub（每行一个）<textarea rows={3} value={config.allowed_subjects.join('\n')}
            onChange={e => setConfig({ ...config, allowed_subjects: e.target.value.split('\n') })} /></label>
          <label className="field">允许的用户组（每行一个）<textarea rows={3} value={config.allowed_groups.join('\n')}
            onChange={e => setConfig({ ...config, allowed_groups: e.target.value.split('\n') })} /></label>
          <p>账号或用户组匹配任意一项即可登录。回调地址：</p><code className="token-value">{callback}</code>
          {config.external_url.startsWith('http:') && <p className="muted">当前使用 HTTP，请在认证服务中明确允许此回调；若不支持，请配置 HTTPS 反向代理。</p>}
          <button className="primary" type="submit">{phase === 'saving' ? '正在保存…' : '保存统一登录设置'}</button>
          {message && <p role="status">{message}</p>}
        </fieldset>
      </form>}
  </details>;
}
