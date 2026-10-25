# HTTPS 与可信代理

直接 HTTPS 请求会设置 Secure/HttpOnly/SameSite=Lax 会话 Cookie；局域网直接 HTTP 保持兼容。若部署入口始终使用 HTTPS，也可显式设置 `IMAGEFIND_COOKIE_SECURE=true`。

应用启动的 Uvicorn 默认仅信任来自 `127.0.0.1` 的代理信息。远程反向代理应通过 `IMAGEFIND_TRUSTED_PROXY_IPS` 显式列出实际受控代理地址，并由代理覆盖客户端传入的转发头。不使用通配符作为默认配置。直接发送 X-Forwarded-Proto 不会让应用自行信任该头。

发布前应在专用测试入口验证 HTTPS 登录、续期、退出的 Cookie 属性，确认 HTTP 到 HTTPS 跳转、网关 root_path 与反向代理路由一致。当前已完成 ASGI HTTP/HTTPS 及伪造头测试，真实代理 TLS 链路仍待验收。
