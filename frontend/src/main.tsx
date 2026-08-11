import React from "react";
import ReactDOM from "react-dom/client";
import App from "./App";
import { appBase } from "./api";
import "./styles.css";

document.documentElement.dataset.imagefindAccess=appBase==="/"?"direct":"gateway";

function syncVisualViewport(){
  const height=Math.round(window.visualViewport?.height||window.innerHeight);
  document.documentElement.style.setProperty("--imagefind-visual-height",`${height}px`);
  document.documentElement.style.setProperty("--imagefind-sheet-height",`${Math.round(height*.82)}px`);
}
syncVisualViewport();
window.addEventListener("resize",syncVisualViewport,{passive:true});
window.visualViewport?.addEventListener("resize",syncVisualViewport,{passive:true});

ReactDOM.createRoot(document.getElementById("root")!).render(
  <React.StrictMode><App /></React.StrictMode>
);
