package transfer

import "context"

func analysisFinished(status string) bool {
	switch status {
	case "completed", "ready", "indexed", "failed", "error":
		return true
	}
	return false
}
func (e *Engine) refreshMediaStatus(ctx context.Context) {
	tasks, err := e.Store.Tasks()
	if err != nil {
		return
	}
	for _, task := range tasks {
		if ctx.Err() != nil {
			return
		}
		if task.Status != "completed" || task.Target.Kind != "library" {
			continue
		}
		pending := false
		for _, item := range task.Plan {
			if str(item.Meta["registration_id"]) != "" && !analysisFinished(str(item.Meta["media_status"])) {
				pending = true
				break
			}
		}
		if !pending {
			continue
		}
		provider, err := e.Factory.Open(ctx, task.Target)
		if err != nil {
			continue
		}
		library, ok := provider.(*Library)
		if !ok {
			provider.Close()
			continue
		}
		changed := false
		for i := range task.Plan {
			item := &task.Plan[i]
			id := str(item.Meta["registration_id"])
			if id == "" || analysisFinished(str(item.Meta["media_status"])) {
				continue
			}
			receipt, err := library.call(ctx, "GET", "direct-transfers/"+id, nil)
			if err != nil {
				continue
			}
			for _, key := range []string{"media_status", "organization_status"} {
				if value := str(receipt[key]); value != "" && value != str(item.Meta[key]) {
					item.Meta[key] = value
					changed = true
				}
			}
		}
		provider.Close()
		if changed {
			e.mu.Lock()
			// Clearing history during the request must not resurrect that task.
			current, x := e.Store.Task(task.ID)
			if x == nil && current.Status == "completed" {
				_ = e.Store.SaveTask(&task)
			}
			e.mu.Unlock()
		}
	}
}
