'use strict';
// Exercises the trusted status path using only a synthetic installation and in-memory key.
const assert = require('node:assert/strict');
const { generateKeyPairSync } = require('node:crypto');
const { checkHead, report } = require('../live/github.cjs');
const env = process.env;
env.LAB_REPO = 'fixture/sample';
env.LAB_PR = '17';
env.LAB_SHA = '1'.repeat(40);
env.STATUS_APP_ID = '123';
env.STATUS_KEY = generateKeyPairSync('rsa', {modulusLength: 2048}).privateKey.export({format: 'pem', type: 'pkcs8'});
const statuses = [];
let pr;
global.fetch = async (url, options) => {
    let response;
    switch (url) {
        case 'https://api.github.com/repos/fixture/sample/pulls/17': response = pr; break;
        case 'https://api.github.com/repos/fixture/sample/installation': response = {id: 42}; break;
        case 'https://api.github.com/app/installations/42/access_tokens':
            assert.deepEqual(JSON.parse(options.body), {repositories: ['sample'], permissions: {statuses: 'write'}});
            response = {token: 'fixture-installation'}; break;
        case 'https://api.github.com/repos/fixture/sample/statuses/' + '1'.repeat(40):
            statuses.push(JSON.parse(options.body)); break;
        default: throw Error('Unexpected request');
    }
    return {ok: true, json: async () => response};
};
async function main() {
    pr = {state: 'open', base: {repo: {full_name: env.LAB_REPO}, ref: 'main'}, head: {repo: {full_name: 'other/sample'}, sha: env.LAB_SHA}};
    await assert.rejects(() => report('pending'));
    assert.equal(statuses.length, 0);
    pr.head.repo.full_name = env.LAB_REPO;
    await report('pending');
    await report('failure');
    await report('success');
    pr.head.sha = '2'.repeat(40);
    await assert.rejects(checkHead);
    await report('success');  // a race with a changed PR must fail on the original SHA
    assert.equal(process.exitCode, 1);
    process.exitCode = 0;
    assert.deepEqual(statuses.map(s => s.state), ['pending', 'failure', 'success', 'failure']);
    assert.ok(statuses.every(s => s.context === 'usersync/protected-live'));
    console.log('PASS: protected admission, exact-head status transitions, obsolete-head rejection');
}
main().catch(() => { console.error('Protected status guard test failed'); process.exitCode = 1; });
