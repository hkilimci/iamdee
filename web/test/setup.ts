import { GlobalRegistrator } from "@happy-dom/global-registrator";
GlobalRegistrator.register();

// The page is served from iamdee://app/, so relative URLs resolve there (or
// against the document's folder) and never to the network.
const base = document.createElement("base");
base.href = "iamdee://app/index.html";
document.head.prepend(base);
