package main

import (
	"context"
	"encoding/json"
	"imagefind/transfer-linux/internal/transfer"
	"log"
	"net"
	"net/http"
	"os"
	"os/signal"
	"syscall"
	"time"
)

func env(k, fallback string) string {
	if v := os.Getenv(k); v != "" {
		return v
	}
	return fallback
}
func main() {
	if len(os.Args) > 1 && os.Args[1] == "healthcheck" {
		addr := env("TRANSFER_ADDR", ":8080")
		_, port, err := net.SplitHostPort(addr)
		if err != nil {
			os.Exit(1)
		}
		response, err := (&http.Client{Timeout: 3 * time.Second}).Get("http://" + net.JoinHostPort("127.0.0.1", port) + "/healthz")
		if err != nil {
			os.Exit(1)
		}
		response.Body.Close()
		if response.StatusCode != 200 {
			os.Exit(1)
		}
		return
	}
	roots := map[string]string{}
	if e := json.Unmarshal([]byte(env("TRANSFER_ROOTS", `{"文件":"/files"}`)), &roots); e != nil {
		log.Fatal("TRANSFER_ROOTS 必须是目录名到绝对路径的 JSON")
	}
	cfg := transfer.Config{DataDir: env("TRANSFER_DATA_DIR", "/data"), Addr: env("TRANSFER_ADDR", ":8080"), WebDir: env("TRANSFER_WEB_DIR", "/app/web"), AdminPasswordFile: os.Getenv("TRANSFER_ADMIN_PASSWORD_FILE"), SevenZip: env("TRANSFER_7ZIP", "7zz"), Roots: roots}
	app, e := transfer.NewServer(cfg)
	if e != nil {
		log.Fatal(e)
	}
	if e = app.Engine.Start(); e != nil {
		log.Fatal(e)
	}
	server := &http.Server{Addr: cfg.Addr, Handler: app.Handler(), ReadHeaderTimeout: 10 * time.Second, IdleTimeout: 60 * time.Second}
	ctx, stop := signal.NotifyContext(context.Background(), os.Interrupt, syscall.SIGTERM)
	defer stop()
	go func() {
		<-ctx.Done()
		shutdown, cancel := context.WithTimeout(context.Background(), 20*time.Second)
		defer cancel()
		_ = server.Shutdown(shutdown)
	}()
	log.Printf("ImageFind 传输 %s listening on %s", transfer.Version, cfg.Addr)
	if e = server.ListenAndServe(); e != nil && e != http.ErrServerClosed {
		log.Print(e)
	}
	app.Close()
}
