'use strict';
const { sign } = require('node:crypto');
const env = process.env;

function inputs() {
    if (!/^[\w.-]+\/[\w.-]+$/.test(env.LAB_REPO || '') ||
        !/^[1-9]\d{0,8}$/.test(env.LAB_PR || '') ||
        !/^[0-9a-f]{40}$/.test(env.LAB_SHA || '')) throw Error('Invalid inputs');
}
async function github(path, options = {}) {
    const r = await fetch('https://api.github.com' + path, {
        ...options, redirect: 'error', signal: AbortSignal.timeout(15000),
        headers: { Accept: 'application/vnd.github+json', ...options.headers }
    });
    if (!r.ok) throw Error('GitHub API refused request');
    return r.json();
}
async function checkHead() {
    inputs();
    const pr = await github(`/repos/${env.LAB_REPO}/pulls/${env.LAB_PR}`);
    if (pr.state !== 'open' || pr.base.repo.full_name !== env.LAB_REPO || pr.base.ref !== 'main' ||
        pr.head.repo?.full_name !== env.LAB_REPO || pr.head.sha !== env.LAB_SHA)
        throw Error('Ineligible PR');
}
async function report(state) {
    inputs();
    if (!['pending','success','failure','error'].includes(state)) throw Error('Invalid state');
    // Never mark an obsolete or cross-repository head pending/successful.
    if (state === 'pending') await checkHead();
    if (state === 'success') {
        try { await checkHead(); } catch { state = 'failure'; process.exitCode = 1; }
    }
    const b64 = value => Buffer.from(JSON.stringify(value)).toString('base64url');
    const now = Math.floor(Date.now() / 1000);
    const body = b64({ alg: 'RS256', typ: 'JWT' }) + '.' +
        b64({ iat: now - 60, exp: now + 480, iss: env.STATUS_APP_ID });
    const jwt = body + '.' + sign('sha256', Buffer.from(body), env.STATUS_KEY.replace(/\\n/g, '\n')).toString('base64url');
    const auth = { Authorization: 'Bearer ' + jwt };
    const installation = await github(`/repos/${env.LAB_REPO}/installation`, {headers: auth});
    const token = (await github(`/app/installations/${installation.id}/access_tokens`, {
        method: 'POST', headers: auth, body: JSON.stringify({
            repositories: [env.LAB_REPO.split('/')[1]], permissions: {statuses: 'write'}
        })
    })).token;
    await github(`/repos/${env.LAB_REPO}/statuses/${env.LAB_SHA}`, {
        method: 'POST', headers: {Authorization: 'Bearer ' + token},
        body: JSON.stringify({state, context: 'usersync/protected-live', description: 'Protected UserSync lab: ' + state,
            target_url: `${env.SYSTEM_COLLECTIONURI}${env.SYSTEM_TEAMPROJECTID}/_build/results?buildId=${env.BUILD_BUILDID}`})
    });
}
module.exports = { checkHead, report };
if (require.main === module) {
    const state = process.argv[2] === 'final' ? (env.LAB_RESULT === 'Succeeded' ? 'success' : 'failure') : process.argv[2];
    report(state).catch(() => { console.error('Protected status update failed; reconcile this SHA.'); process.exitCode = 1; });
}
