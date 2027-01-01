"""Validate a release tag against the package version."""
import json
import os
from pathlib import Path
import re
import sys
import tomllib

tag = os.environ.get("GITHUB_REF_NAME", "")
if not re.fullmatch(r"v(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)(?:-[0-9A-Za-z.-]+)?", tag):
    sys.exit("Expected a semantic version tag such as v1.0.0")
language = sys.argv[1]
if language in ("c", "cpp"):
    version = re.search(r"project\([^)]*VERSION\s+([0-9.]+)", Path("CMakeLists.txt").read_text()).group(1)
elif language == "csharp":
    version = re.search(r"<Version>([^<]+)</Version>", Path("Kivo/Kivo.csproj").read_text()).group(1)
elif language in ("java", "kotlin"):
    version = re.search(r'^version\s*=\s*"([^"]+)"', Path("build.gradle.kts").read_text(), re.M).group(1)
elif language == "elixir":
    version = re.search(r'version:\s*"([^"]+)"', Path("mix.exs").read_text()).group(1)
elif language == "javascript":
    version = json.loads(Path("package.json").read_text())["version"]
elif language == "python":
    version = tomllib.loads(Path("pyproject.toml").read_text())["project"]["version"]
else:
    version = tag[1:]
if tag != "v" + version:
    sys.exit(f"Tag {tag} does not match package version {version}")
print("Release tag validated:", tag)
