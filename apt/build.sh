#!/bin/sh
set -eu
cd "$(dirname "$0")"

# The bikeshaving apt repository, apt.bikeshaving.org: the debs from the
# latest published GitHub release of each repository below, indexed and
# signed into a static tree under public/, ready for `npx wrangler deploy`.
# Signing prompts for the passphrase of the local "Bike Shaving apt
# repository" key, so this is run by a person, never CI.
#
#   apt/build.sh           build and sign
#   apt/build.sh --check   download, verify and index, but sign nothing
#
# Needs gh, dpkg (dpkg-deb and dpkg-scanpackages) and gnupg.

KEY=3019CB51FCD7B73E6D97B9B266044CE799073D97
REPOS="bikeshaving/ipabet bikeshaving/dim"
ARCHES="amd64 arm64"

CHECK=
if [ "${1:-}" = --check ]; then
	CHECK=1
fi

rm -rf public tmp
mkdir -p tmp public/pool/main
cp index.html public/

for repo in $REPOS; do
	dir="tmp/$(basename "$repo")"
	mkdir -p "$dir"
	# The latest published release, which is never a prerelease or a draft.
	# A repository with none yet is left out; any other failure stops the
	# build, so a dropped download can't drop a package from the index.
	latest=$(gh release list --repo "$repo" --exclude-drafts --exclude-pre-releases --limit 1 --json tagName --jq '.[].tagName')
	if [ -z "$latest" ]; then
		echo "no published release yet: $repo"
		continue
	fi
	gh release download "$latest" --repo "$repo" --pattern '*.deb' --dir "$dir"

	# The GPG signature below launders whatever is signed into something
	# every apt client trusts, so first prove each deb is the byte-exact
	# output of its own repository's CI: the attestation that repository's
	# release workflow gave it on a version tag. An attestation from any
	# other workflow, ref or repository does not count.
	for f in "$dir"/*.deb; do
		gh attestation verify "$f" --repo "$repo" \
			--cert-identity-regex "^https://github\.com/$repo/\.github/workflows/release\.yml@refs/tags/v" \
			>/dev/null
		echo "attestation verified: $repo $(basename "$f")"
	done
done

# Release assets may carry version-less names for stable URLs; the pool
# names each deb name_version_arch from its own control fields.
for f in tmp/*/*.deb; do
	[ -e "$f" ] || continue
	pkg=$(dpkg-deb -f "$f" Package)
	ver=$(dpkg-deb -f "$f" Version)
	arch=$(dpkg-deb -f "$f" Architecture)
	cp "$f" "public/pool/main/${pkg}_${ver}_${arch}.deb"
done

cd public
for arch in $ARCHES; do
	mkdir -p "dists/stable/main/binary-$arch"
	dpkg-scanpackages --arch "$arch" pool > "dists/stable/main/binary-$arch/Packages"
	gzip -9 -kf "dists/stable/main/binary-$arch/Packages"
done

cd dists/stable
{
	echo "Origin: Bike Shaving"
	echo "Label: Bike Shaving"
	echo "Suite: stable"
	echo "Codename: stable"
	echo "Architectures: $ARCHES"
	echo "Components: main"
	echo "Date: $(date -u '+%a, %d %b %Y %H:%M:%S UTC')"
	echo "SHA256:"
	find main -type f | sort | while read -r f; do
		printf ' %s %16d %s\n' "$(shasum -a 256 "$f" | cut -d' ' -f1)" "$(wc -c < "$f")" "$f"
	done
} > Release

if [ -n "$CHECK" ]; then
	echo
	echo "Checked and indexed in apt/public; nothing signed. Packages:"
	grep -h '^Package\|^Version\|^Architecture' main/binary-*/Packages | paste - - -
	exit 0
fi

gpg --local-user "$KEY" --batch --yes --armor --detach-sign --output Release.gpg Release
gpg --local-user "$KEY" --batch --yes --clearsign --output InRelease Release
cd ../..

gpg --export --armor "$KEY" > bikeshaving.asc
gpg --export "$KEY" > bikeshaving.gpg

echo
echo "Repository built in apt/public — deploy with: cd apt && npx wrangler deploy"
