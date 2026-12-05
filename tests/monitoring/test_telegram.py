"""Render without sending: AMTOOL=amtool python tests/monitoring/test_telegram.py (needs ruamel.yaml)."""
import json
import os
import subprocess
import tempfile
import unittest
from pathlib import Path

from ruamel.yaml import YAML

RELEASE = Path(__file__).resolve().parents[2] / 'kubernetes/apps/base/monitoring/kube-prometheus-stack/helm-release.yaml'
VALUES = YAML(typ='safe').load(RELEASE)['spec']['values']
COMMAND = 'kubectl get events -A --field-selector reason=Evicted'


def alert(status, pod, url='https://example.org/runbook'):
    return dict(status=status, labels=dict(alertname='Example', namespace='payments', pod=pod),
                annotations=dict(summary='Queue < threshold', runbook_url=url, action='Check A & B'),
                startsAt='2026-11-30T11:14:00Z', endsAt='2026-11-30T11:20:00Z')


def render(*alerts):
    def common(key):
        return {k: v for k, v in alerts[0][key].items() if all(a[key].get(k) == v for a in alerts)}

    payload = dict(status='firing' if any(a['status'] == 'firing' for a in alerts) else 'resolved',
                   alerts=alerts, commonLabels=common('labels'), commonAnnotations=common('annotations'))
    with tempfile.TemporaryDirectory() as tmp:
        tmpl, data = Path(tmp) / 'telegram.tmpl', Path(tmp) / 'data.json'
        tmpl.write_text(VALUES['alertmanager']['templateFiles']['telegram.tmpl'])
        data.write_text(json.dumps(payload))
        return subprocess.check_output([os.getenv('AMTOOL', 'amtool'), 'template', 'render',
                                        f'--template.glob={tmpl}', f'--template.data={data}',
                                        '--template.text={{ template "telegram.message" . }}'], text=True)


class TelegramTest(unittest.TestCase):
    def test_mixed_group(self):
        msg = render(alert('resolved', 'pod-old'), alert('firing', 'pod-new'))
        self.assertIn('1 firing, 1 resolved', msg.lower())
        self.assertLess(msg.index('pod-new'), msg.index('pod-old'))
        self.assertEqual(msg.count('payments'), 1)
        self.assertEqual(msg.count('https://example.org/runbook'), 1)
        self.assertNotIn('Check A', msg)
        self.assertIn('6:14 AM', msg)

    def test_eviction_action(self):
        annotations = VALUES['defaultRules']['additionalRuleAnnotations']['KubeNodeEviction']
        a = alert('firing', 'unused')
        a['labels'] = dict(alertname='KubeNodeEviction', node='worker-5')
        a['annotations'].update(summary='A pod exceeded its emptyDir limit.', action=annotations.get('action', ''))
        self.assertIn(COMMAND, render(a))

    def test_individual_runbooks_and_html(self):
        msg = render(alert('resolved', 'pod-1'), alert('resolved', 'pod-2', 'https://example.org/other'))
        for url in ('https://example.org/runbook', 'https://example.org/other'):
            self.assertIn(url, msg)
        self.assertIn('Queue &lt; threshold', msg)
        self.assertIn('resolved', msg.lower())

    def test_single_action_is_escaped(self):
        self.assertIn('Check A &amp; B', render(alert('firing', 'pod-1')))


if __name__ == '__main__':
    unittest.main()
