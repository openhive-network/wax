import { chromium, test as base, type BrowserContext } from "@playwright/test";
import { dirname } from "path";
import { fileURLToPath } from "url";

import { type TTestAccountAuthorityData, prepareTestingEnvironemnt } from "../../common-data"; 
import { _ } from "@hiveio/wax";

type TExtensionServiceWorkerGlobal = {
  chrome: { storage: { local: { set(items: Record<string, unknown>): Promise<void> } } }
};

export const test = base.extend<{
  context: BrowserContext,
  extensionId: string
  ,baseDirectoryPath: string
  ,testedAccountAuthorityData: TTestAccountAuthorityData
}>({
  context: async ({}, use) => {
    console.log('Launched browser');
    const browserContext = await chromium.launchPersistentContext('', { headless: false }); //typeof process.env.PLAYWRIGHT_HEADLESS === "undefined" });

    console.log('Before use browserContext');
    await use(browserContext);

    console.log('Attempting to close browserContext');
    await browserContext.close();
  },
  extensionId: async ({ context }, use) => {
    let [background] = context.serviceWorkers();
    if (!background)
      background = await context.waitForEvent('serviceworker');

    /**
     * Keychain preferences which can't be set through its UI in this test, stored before any extension page is opened:
     * - while OPEN_SIDE_PANEL_BY_DEFAULT is unset (it defaults to true), Keychain treats a page loaded from popup.html as its
     *   toolbar popup, moves itself to the side panel or a detached tab and closes that page - the one the test drives,
     * - the "add an EVM account" guided tour starts as soon as a Hive account is added and blocks the account selector
     *   until an EVM account is created, so it is stored as dismissed.
     */
    await background.evaluate(async () => {
      const { chrome } = globalThis as unknown as TExtensionServiceWorkerGlobal;
      await chrome.storage.local.set({
        OPEN_SIDE_PANEL_BY_DEFAULT: false,
        GUIDED_TOURS: { add_evm_account: { status: 'dismissed', currentStep: 0 } }
      });
    });

    const extensionId = background.url().split('/')[2];
    await use(extensionId);
  },
  baseDirectoryPath: async ({}, use) => {
    const __dirname = dirname(fileURLToPath(import.meta.url));
    await use(__dirname);
  },
  testedAccountAuthorityData: async ({}, use) => {
    const data = await prepareTestingEnvironemnt();
    await use(data);
  }
});
