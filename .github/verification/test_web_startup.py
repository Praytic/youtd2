from pathlib import Path
import shutil
import subprocess
import unittest


ROOT = Path(__file__).resolve().parents[2]
SHELL = ROOT / "build" / "web" / "full-size.html"
HARNESS = r"""
const assert = require('node:assert/strict');
const fs = require('node:fs');
const vm = require('node:vm');

const html = fs.readFileSync(process.argv[1], 'utf8');
const source = [...html.matchAll(/<script>([\s\S]*?)<\/script>/g)]
    .map((match) => match[1]).find((script) => script.includes('GODOT_CONFIG'));
assert.ok(source, 'web startup script missing');

function makeElement() {
    return {
        style: {},
        children: [],
        get lastChild() { return this.children.at(-1); },
        removeChild(child) { this.children.splice(this.children.indexOf(child), 1); },
        appendChild(child) { this.children.push(child); },
    };
}

async function boot(scenario) {
    const elements = Object.fromEntries([
        'status-progress', 'status-progress-inner', 'status-indeterminate', 'status-notice'
    ].map((id) => [id, makeElement()]));
    const errors = [];
    const reports = [];
    let requests = 0;
    let starts = 0;
    const context = {
        console: { error: (message) => errors.push(message) },
        document: {
            getElementById: (id) => elements[id],
            createTextNode: (text) => ({ text }),
            createElement: (tag) => ({ tag }),
            head: {
                appendChild(script) {
                    assert.equal(script.src, 'index.js');
                    requests++;
                    queueMicrotask(() => {
                        if (scenario === 'retry-success') {
                            context.Engine = FakeEngine;
                            script.onload();
                        } else if (scenario === 'retry-no-engine') {
                            script.onload();
                        } else {
                            script.onerror();
                        }
                    });
                },
            },
        },
        requestAnimationFrame() {},
        setTimeout() {},
    };
    context.window = context;
    if (scenario !== 'blocked-sentry') {
        context.Sentry = { captureException: (error) => {
            reports.push(error);
            if (scenario === 'reporting-error') throw new Error('reporting unavailable');
        } };
    }
    class FakeEngine {
        constructor() {
            if (scenario === 'constructor-error') throw new Error('constructor failed');
        }
        static getMissingFeatures() {
            if (scenario === 'unsupported') return ['WebGL2'];
            return [];
        }
        startGame(options) {
            starts++;
            if (scenario === 'network-error' || scenario === 'reporting-error') {
                return Promise.reject(new Error('network error'));
            }
            if (scenario === 'numeric-message') return Promise.reject({message: 123});
            if (scenario === 'undefined-rejection') return Promise.reject(undefined);
            if (scenario === 'sync-error') throw new Error('start failed');
            options.onProgress(50, 100);
            return Promise.resolve();
        }
    }

    if (!scenario.startsWith('retry-') && scenario !== 'blocked-sentry') {
        context.Engine = FakeEngine;
    }

    vm.runInNewContext(source, context);
    // Flush the synthetic script load and promise continuations.
    await new Promise((resolve) => setImmediate(resolve));
    return {
        requests, starts, errors, reports,
        notice: elements['status-notice'].children.map((child) => child.text || '').join(' '),
        noticeMode: elements['status-notice'].style.display,
    };
}

(async () => {
    const scenario = process.argv[2];
    const result = await boot(scenario);
    if (scenario === 'success' || scenario === 'retry-success') {
        assert.equal(result.requests, scenario === 'success' ? 0 : 1);
        assert.equal(result.starts, 1);
        assert.equal(result.noticeMode, 'none');
        assert.equal(result.reports.length, 0);
    } else {
        assert.equal(result.noticeMode, 'flex');
        assert.ok(result.errors.length);
        if (scenario.startsWith('retry-') || scenario === 'blocked-sentry') {
            assert.equal(result.requests, 1);
            assert.equal(result.starts, 0);
            assert.match(result.notice, /reload the page/i);
        } else if (scenario === 'unsupported') {
            assert.equal(result.starts, 0);
            assert.match(result.notice, /WebGL2/);
        } else if (scenario === 'undefined-rejection') {
            assert.equal(result.starts, 1);
            assert.match(result.notice, /failed to start/i);
        } else if (scenario === 'numeric-message') {
            assert.match(result.notice, /123/);
        } else {
            assert.match(result.notice, /network error|constructor failed|start failed/);
        }
        assert.equal(result.reports.length, ['unsupported', 'blocked-sentry'].includes(scenario) ? 0 : 1);
    }
})().catch((error) => { console.error(error); process.exitCode = 1; });
"""


@unittest.skipUnless(shutil.which("node"), "Node.js is required for JavaScript startup tests")
class WebStartupTest(unittest.TestCase):
    def test_web_startup(self):
        for scenario in (
            "success", "retry-success", "retry-error", "retry-no-engine", "blocked-sentry",
            "unsupported", "network-error", "undefined-rejection", "constructor-error", "sync-error",
            "reporting-error", "numeric-message",
        ):
            with self.subTest(scenario=scenario):
                result = subprocess.run(
                    ["node", "-e", HARNESS, str(SHELL), scenario],
                    capture_output=True, text=True, timeout=15,
                )
                self.assertEqual(result.returncode, 0, result.stderr)


if __name__ == "__main__":
    unittest.main()
