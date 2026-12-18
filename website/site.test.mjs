import { test, expect } from "bun:test";
import { build, policyHTML } from "./build.mjs";

test("policy rendering keeps headings, email links and plain text safe", () => {
  const html = policyHTML("# Policy\n\nContact imranbarbhuiya.fsd@gmail.com");
  expect(html).toContain("<h1>Policy</h1>");
  expect(html).toContain('mailto:imranbarbhuiya.fsd@gmail.com');
  expect(html).not.toContain("<script");
});

test("build produces a self-contained site with pinned media", async () => {
  await build();
  for (const path of [
    "index.html",
    "privacy/index.html",
    "assets/run.webp",
    "assets/sleep.webp",
    "assets/wake.webp",
    "assets/rest.webp",
    "assets/today.png",
    "assets/tour.mp4",
    "_headers",
  ]) {
    expect(await Bun.file(`dist/${path}`).exists()).toBe(true);
  }
  expect(await Bun.file("dist/index.html").text()).toContain("Know your");
  expect((await Bun.file("dist/assets/tour.mp4").arrayBuffer()).byteLength).toBeGreaterThan(100_000);
});

test("static server handles privacy, not found and media range requests", async () => {
  await build();
  const { serve } = await import("./serve.mjs");

  const privacy = await serve(new Request("http://localhost/privacy/"));
  expect(privacy.status).toBe(200);
  expect(await privacy.text()).toContain("Pulsewire privacy policy");

  const missing = await serve(new Request("http://localhost/missing"));
  expect(missing.status).toBe(404);
  expect(missing.headers.get("X-Content-Type-Options")).toBe("nosniff");

  const range = await serve(new Request("http://localhost/assets/tour.mp4", {
    headers: { Range: "bytes=0-31" },
  }));
  expect(range.status).toBe(206);
  expect(range.headers.get("Content-Range")).toMatch(/^bytes 0-31\//);
  expect((await range.arrayBuffer()).byteLength).toBe(32);
});
