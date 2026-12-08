import assert from "node:assert/strict";
import { mkdir } from "node:fs/promises";
import { join, resolve } from "node:path";
import { chromium } from "playwright";

const output = resolve(process.argv[2] ?? "docs/evidence/spread-v2/captures");
await mkdir(output, { recursive: true });
const browser = await chromium.launch();
const board = new URL("./storyboard.html", import.meta.url).href;

try {
  for (const layout of [
    { name: "phone-light", width: 390, colorScheme: "light" },
    { name: "split-width-dark", width: 820, colorScheme: "dark" },
    { name: "comparison-light", width: 1024, colorScheme: "light" },
    { name: "phone-large-text-dark", width: 320, colorScheme: "dark", largeText: true },
  ]) {
    const context = await browser.newContext({
      viewport: { width: layout.width, height: 900 },
      colorScheme: layout.colorScheme,
      reducedMotion: "reduce",
    });
    const page = await context.newPage();
    await page.goto(board);
    if (layout.largeText) {
      await page.addStyleTag({ content: ":root { font-size: 150%; }" });
      await page.locator("#widget-role, #live-role").evaluateAll(nodes => {
        for (const node of nodes) node.textContent = "Community planning and volunteer coordination";
      });
      await page.locator("#event-title").fill("Planning review with the accessibility advisory group and volunteers");
      await page.locator("summary").click();
    }
    const layoutResult = await page.evaluate(() => ({
      overflows: document.documentElement.scrollWidth > innerWidth,
      missingImages: Array.from(document.images).filter(image => !image.complete || !image.naturalWidth).length,
      undersized: Array.from(document.querySelectorAll("button,input,select,summary"))
        .filter(element => element.getClientRects().length && element.getBoundingClientRect().height < 44).length,
    }));
    assert.deepEqual(layoutResult, { overflows: false, missingImages: 0, undersized: 0 }, layout.name);
    await page.screenshot({ path: join(output, layout.name + ".jpg"), type: "jpeg", quality: 89, fullPage: true });
    await context.close();
  }

  const unsupported = await browser.newPage({ viewport: { width: 390, height: 900 } });
  const unavailableBoard = new URL(board);
  unavailableBoard.searchParams.set("share", "unsupported");
  await unsupported.goto(unavailableBoard.href);
  assert.equal(await unsupported.getByRole("button", { name: "Save task" }).isVisible(), false);
  await unsupported.locator("#unsupported-share").screenshot({
    path: join(output, "unsupported-share-composition.jpg"), type: "jpeg", quality: 89,
  });
  await unsupported.getByRole("button", { name: "Cancel" }).click();
  assert.equal(await unsupported.locator("#source-status").innerText(), "Returned to the source app");
  await unsupported.close();

  const context = await browser.newContext({
    viewport: { width: 1024, height: 1030 },
    recordVideo: { dir: output, size: { width: 1024, height: 1030 } },
  });
  const page = await context.newPage();
  const video = page.video();
  await page.goto(board);
  await page.waitForTimeout(500);
  await page.keyboard.press("Tab");
  assert.equal(await page.evaluate(() => document.activeElement.getAttribute("aria-label")), "Log 15 minutes");
  await page.keyboard.press("Enter");
  assert.match(await page.locator("#widget-status").innerText(), /15 minutes captured/);
  assert.equal(await page.locator(".balance").first().innerText(), "6h");
  assert.equal(await page.getByRole("button", { name: "Log 15 minutes", exact: true }).isDisabled(), true);
  await page.waitForTimeout(800);
  await page.getByRole("button", { name: "Pause", exact: true }).click();
  assert.equal(await page.locator("#timer-state").innerText(), "Paused");
  await page.waitForTimeout(800);
  await page.getByRole("button", { name: "Resume" }).click();
  await page.waitForTimeout(500);
  await page.getByRole("button", { name: "Save time" }).click();
  assert.match(await page.locator("#timer-state").innerText(), /Waiting to save/);
  await page.waitForTimeout(650);
  await page.getByRole("button", { name: "Save task" }).click();
  assert.equal(await page.locator("#share-status").innerText(), "");
  await page.getByLabel("Life card").selectOption("Work");
  await page.locator("summary").click();
  assert.match(await page.locator("details p").innerText(), /50 minutes/);
  await page.waitForTimeout(900);
  await page.getByRole("button", { name: "Save task" }).click();
  assert.match(await page.locator("#share-status").innerText(), /Open Spread to finish saving/);
  await page.waitForTimeout(1_100);
  await page.getByRole("button", { name: "Cancel" }).click();
  assert.equal(await page.locator("#share-status").innerText(), "Canceled");
  assert.equal(await page.getByLabel("Life card").inputValue(), "");
  await page.waitForTimeout(800);
  await context.close();
  await video.saveAs(join(output, "storyboard-interactions.webm"));
  await video.delete();
  console.log("Four layouts reviewed by geometry checks. Storyboard interactions recorded.");
} finally {
  await browser.close();
}
