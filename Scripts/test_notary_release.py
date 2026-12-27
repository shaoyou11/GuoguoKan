"""No credentials or network required. Exercise the actual release state transitions."""
import json
import os
from pathlib import Path
from tempfile import TemporaryDirectory
import unittest
from unittest.mock import patch

import notary_release as n


class DraftTests(unittest.TestCase):
    def test_patch_keeps_tag_and_commit(self):
        state = dict(tag=n.TAG, sha="abc", phase="pending")
        draft = dict(id=1, draft=True, tag_name=n.TAG, author={"login":"github-actions[bot]"},
                     body=n.MARKER+json.dumps(state), target_commitish="abc", name="待公证 "+n.TAG)
        broken = dict(draft,tag_name="untagged-123")
        self.assertIsNone(n.state_of(broken))
        with patch.object(n,"api",side_effect=[{"sha":"abc"},broken,draft]) as api:
            self.assertEqual(n.state_of(broken, recover=True),state)
            self.assertEqual(api.call_args.kwargs["tag_name"], n.TAG)
            self.assertNotIn("target_commitish", api.call_args.kwargs)
            self.assertTrue(api.call_args.kwargs["draft"])

    def test_moved_tag_never_rebound(self):
        state = dict(tag=n.TAG,sha="abc",phase="pending")
        draft = dict(id=1, draft=True, tag_name="untagged-123", author={"login":"github-actions[bot]"},
                     body=n.MARKER+json.dumps(state), target_commitish="abc", name="待公证 "+n.TAG)
        with patch.object(n,"api",return_value={"sha":"other"}) as api, self.assertRaises(SystemExit):
            n.state_of(draft, recover=True)
        api.assert_called_once()


class NotaryTests(unittest.TestCase):
    def setUp(self):
        folder = TemporaryDirectory()
        self.addCleanup(folder.cleanup)
        self.out = Path(folder.name)
        self.state = dict(phase="pending", tag=n.TAG, sha="abc", id="12345678-1234-1234-1234-123456789012",
                          archive="pending.zip", checksum="0"*64)
        self.release = dict(id=42, tag_name=n.TAG, draft=True, assets=[], prerelease=False,
                            author={"login":"github-actions[bot]"})
        self.save(self.release, self.state)
        for ctx in [patch.object(n, "OUT", self.out), patch.object(n, "SHA", "abc"),
                    patch.object(n, "releases", return_value=[self.release]),
                    patch.object(n, "save", side_effect=self.save),
                    patch.dict(os.environ, GITHUB_REF="refs/tags/"+n.TAG, RESUME="true",
                               GITHUB_OUTPUT=str(self.out/"result"))]:
            ctx.start()
            self.addCleanup(ctx.stop)

    def save(self, release, state):
        release["body"] = n.MARKER + json.dumps(state)

    def info(self, status):
        return dict(id=self.state["id"], name=self.state["archive"], status=status)

    def test_pending_and_later_approval(self):
        with patch.object(n, "apple", side_effect=[self.info("In Progress"),self.info("Accepted")]) as apple:
            self.assertFalse(n.poll(self.release, self.state))
            self.assertTrue(n.poll(self.release, n.state_of(self.release)))
            self.assertEqual([c.args for c in apple.call_args_list], [("info",self.state["id"])]*2)

    def test_interrupted_save_recovers_without_resubmission(self):
        self.state.pop("id")
        self.state["phase"] = "submitting"
        info = dict(id="12345678-1234-1234-1234-123456789012", name=self.state["archive"], status="Accepted")
        with patch.object(n, "apple", side_effect=[{"history":[info]},info]) as apple:
            self.assertTrue(n.poll(self.release, self.state))
            self.assertEqual([c.args[0] for c in apple.call_args_list], ["history","info"])

    def test_rejected_draft_is_not_dispatched(self):
        with patch.object(n, "apple", return_value=self.info("Invalid")), patch.object(n,"run") as run:
            with self.assertRaises(SystemExit):
                n.poll(self.release, self.state)
            n.scan()
            run.assert_not_called()
            self.assertEqual(n.state_of(self.release)["phase"], "rejected")

    def test_scheduler_uses_original_tag(self):
        with patch.object(n,"run") as run:
            n.scan()
            run.assert_called_once_with("gh","workflow","run","build.yml","--ref",n.TAG,"-f","resume=true")
            self.release["draft"] = False
            n.scan()
            self.assertEqual(run.call_count, 1)

    def test_ready_scan_finishes_only_idle_verified_tag(self):
        self.state.update(phase="ready")
        self.save(self.release, self.state)
        self.release.update(target_commitish="abc", name="待公证 "+n.TAG,
                            assets=[dict(uploader={"login":"github-actions[bot]"})])
        with patch.object(n, "api") as api, patch.object(n,"publish") as finish:
            api.side_effect = [{"total_count":1}, {"total_count":0}, {"sha":"other"},
                               {"total_count":0}, {"sha":"abc"}]
            n.scan()
            with self.assertRaises(SystemExit):
                n.scan()
            finish.assert_not_called()
            n.scan()
            finish.assert_called_once_with(self.release, self.state)

    def test_unrelated_draft_is_ignored(self):
        self.release["author"]["login"]="other"
        self.assertIsNone(n.state_of(self.release))

    def test_corrupt_package_never_sent(self):
        name = f"submit-{n.VERSION}-{'0'*16}.zip"
        self.state.update(phase="staging",archive=name)
        (self.out/name).write_bytes(b"wrong")
        with patch.object(n, "apple") as apple, self.assertRaises(SystemExit):
            n.poll(self.release, self.state)
        apple.assert_not_called()

    def test_no_rebuild_when_already_published_or_missing(self):
        with patch.object(n, "run", return_value=b"abc"), patch.object(n,"submit") as submit:
            self.release["draft"] = False
            n.main("poll")
            with patch.object(n,"releases",return_value=[]), self.assertRaises(SystemExit):
                n.main("plan")
            submit.assert_not_called()

    def test_publish_preserves_newer_latest_and_validates_assets(self):
        names = [n.ZIP,"SHA256SUMS.txt","appcast.xml"]
        self.state.update(phase="ready",hashes={f:"1"*64 for f in names})
        self.save(self.release,self.state)
        self.release["assets"] = [dict(name=f,digest="sha256:"+"1"*64) for f in names]
        newer = dict(draft=False,prerelease=False,tag_name="v999.0.0")
        with patch.object(n,"releases",return_value=[self.release,newer]), patch.object(n,"api") as api:
            api.side_effect = [self.release,self.release,dict(draft=False,tag_name=n.TAG)]
            n.publish(self.release,self.state)
            self.assertEqual(api.call_args.kwargs["make_latest"],"false")
            self.release["assets"][0]["digest"] = "changed"
            api.side_effect = [self.release]
            with self.assertRaises(SystemExit):
                n.publish(self.release,self.state)


if __name__ == "__main__":
    unittest.main()
