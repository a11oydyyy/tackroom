"""Builds the stand-in home the screen check runs against: a few skills in
Claude Code's and Codex's folders, one broken link, one skill loaded twice,
two copies that differ, and an instruction file. Dates are set relative to
now, so 「2 天前」 reads the same on every run."""
import os, sys, time

home = sys.argv[1]
now = time.time()

def skill(folder, name, description, body="Steps go here.\n", age_days=2, extra=None):
    path = os.path.join(home, folder, name)
    os.makedirs(path, exist_ok=True)
    with open(os.path.join(path, "SKILL.md"), "w") as f:
        f.write(f"---\nname: {name}\ndescription: {description}\n---\n\n# {name}\n\n{body}")
    for rel, text in (extra or {}).items():
        os.makedirs(os.path.dirname(os.path.join(path, rel)), exist_ok=True)
        with open(os.path.join(path, rel), "w") as f:
            f.write(text)
    stamp = now - age_days * 86400
    for root, _, files in os.walk(path):
        for name_ in files:
            os.utime(os.path.join(root, name_), (stamp, stamp))
    return path

skill(".claude/skills", "meeting-notes", "Turn a meeting transcript into decisions and to-dos.")
skill(".claude/skills", "pdf-tools", "Read, merge and convert PDF files.", extra={"scripts/merge.py": "print('merge')\n"})
skill(".codex/skills", "pdf-tools", "Read, merge and convert PDF files.", body="Older steps.\n", age_days=9)
skill(".codex/skills", "web-research", "Search the web and summarize sources.", age_days=5)
real = skill("dev/my-skills", "release-notes", "Write release notes from a list of changes.", age_days=1)
os.makedirs(os.path.join(home, ".agents/skills"), exist_ok=True)
for entry in [".codex/skills/release-notes", ".agents/skills/release-notes"]:
    os.symlink(real, os.path.join(home, entry))
os.symlink(os.path.join(home, "gone/old-helper"), os.path.join(home, ".claude/skills/old-helper"))
skill(".codex/skills", "poster-kit", "Lay out posters from a short brief.", extra={"scripts/render.sh": "echo render\n"}, age_days=12)
os.makedirs(os.path.join(home, ".claude"), exist_ok=True)
with open(os.path.join(home, ".claude/CLAUDE.md"), "w") as f:
    f.write("# Notes for Claude\n\nKeep answers short.\n")
