package transfer

func providerCapabilities(p Provider, path string) Capabilities {
	if a, ok := p.(*ArchiveProvider); ok {
		return a.Capabilities()
	}
	if _, ok := p.(*Cloud); ok {
		return Capabilities{Write: false, Cut: false, Reason: "云盘授权用于已绑定媒体库直传"}
	}
	if local, ok := p.(*Local); ok && !localWritable(local, path) {
		return Capabilities{Reason: "目录只读或当前用户没有写入权限"}
	}
	return Capabilities{Write: true, Cut: true}
}
