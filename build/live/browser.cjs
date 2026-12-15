'use strict';
const fs = require('node:fs');
const path = require('node:path');
const { checkHead } = require('./github.cjs');
const env = process.env;
const results = { 'approved-revision': 'NOT RUN', 'interactive-sign-in': 'NOT RUN', 'app-only-sync': 'NOT RUN' };

async function main() {
    let browser, stage = 'approved-revision';
    let origin;
    const issuer = 'https://login.microsoftonline.com';
    const requireTrue = ok => { if (!ok) throw Error('Scenario failed'); };
    const revision = async () => {
        // Served by the lab release controller, not an endpoint supplied by the sample.
        const r = await fetch(origin + '/.well-known/usersync-revision', { redirect: 'error', cache: 'no-store', signal: AbortSignal.timeout(15000) });
        requireTrue(r.ok && (await r.text()).trim() === env.LAB_SHA);
    };
    try {
        await checkHead();
        origin = new URL(env.LAB_ORIGIN).origin;
        const guid = /^[0-9a-f]{8}(-[0-9a-f]{4}){3}-[0-9a-f]{12}$/i;
        requireTrue(origin.startsWith('https://') && env.LAB_ORIGIN === origin && guid.test(env.LAB_TENANT) && guid.test(env.LAB_CLIENT));
        await revision();
        results[stage] = 'PASS';
        stage = 'interactive-sign-in';
        const { chromium } = require('playwright');
        // The authorized ordinary user completes Entra sign-in/MFA on the private agent desktop.
        // Never import a browser profile, replay session cookies, or automate a consent prompt.
        browser = await chromium.launch({ channel: 'msedge', headless: false });
        const context = await browser.newContext();
        context.setDefaultTimeout(45000);
        const page = await context.newPage();
        await page.goto(origin + '/Account/Index');
        const authRequest = page.waitForRequest(req => {
            const u = new URL(req.url());
            return req.isNavigationRequest() && u.origin === issuer && u.pathname.endsWith('/authorize') &&
                u.searchParams.get('client_id') === env.LAB_CLIENT && u.searchParams.get('response_type') === 'id_token' &&
                u.searchParams.get('redirect_uri') === origin + '/';
        });
        await Promise.all([authRequest, page.locator('a[href="/Account/SignIn"]').click()]);
        await page.waitForURL(u => u.origin === origin && /^\/User\/?$/i.test(u.pathname), {timeout: 240000});
        requireTrue((await page.locator('h2').innerText()).trim().toLowerCase() === 'users for tenant ' + env.LAB_TENANT.toLowerCase());
        results[stage] = 'PASS';

        stage = 'app-only-sync';
        const sync = page.waitForResponse(r => {
            const u = new URL(r.url());
            return r.request().method() === 'GET' && u.origin === origin && u.pathname === '/api/sync' &&
                u.searchParams.get('tenantId')?.toLowerCase() === env.LAB_TENANT.toLowerCase();
        });
        const [response] = await Promise.all([sync, page.locator('button.sync').click()]);
        requireTrue(response.status() === 204);
        await page.reload();
        requireTrue(await page.locator('table tbody tr td:nth-child(2)').evaluateAll(cells => cells.some(c => c.textContent.trim().length > 0)));
        await revision();
        await checkHead();
        results[stage] = 'PASS';
    } catch {
        results[stage] = 'FAIL';
        process.exitCode = 1;
    } finally {
        try { if (browser) await browser.close(); } finally {
            fs.mkdirSync(env.LAB_RESULTS, {recursive: true});
            fs.writeFileSync(path.join(env.LAB_RESULTS, 'results.json'), JSON.stringify(results, null, 2));
            for (const [name, result] of Object.entries(results)) console.log(`${name}: ${result}`);
            if (!Object.values(results).every(r => r === 'PASS')) process.exitCode = 1;
        }
    }
}
main().catch(() => { console.error('Live runner unavailable'); process.exitCode = 1; });
