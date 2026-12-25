.SILENT:

.PHONY: lint
lint:
	ansible-lint -v

.PHONY: test.sanity
test.sanity: clean
	ansible-test sanity --docker -v --exclude LICENSE

.PHONY: test
test: lint test.sanity molecule

.PHONY: molecule
molecule:
ifdef role
	molecule test -s $(role)
else
	molecule test --all
endif

.PHONY: molecule.create
molecule.create:
ifdef role
	molecule create -s $(role)
else
	molecule create --all
endif

.PHONY: molecule.converge
molecule.converge:
ifdef role
	molecule converge -s $(role)
else
	molecule converge --all
endif

.PHONY: molecule.verify
molecule.verify:
ifdef role
	molecule verify -s $(role)
else
	molecule verify --all
endif

.PHONY: molecule.idempotence
molecule.idempotence:
ifdef role
	molecule idempotence -s $(role)
else
	molecule idempotence --all
endif

.PHONY: molecule.destroy
molecule.destroy:
ifdef role
	molecule destroy -s $(role)
else
	molecule destroy --all
endif

.PHONY: clean
clean:
	rm -rf build/
	find . -name ".ansible" -type d -exec rm -rf {} +

# Document a single role with `make docs role=rolename`
# Document all roles with `make docs`
# All roles should contain meta/main.yml and meta/argument_specs.yml for aar-doc to work
.PHONY: docs
docs: clean
ifdef role
	aar-doc roles/$(role) defaults && \
	aar-doc --output-file REFERENCE.md roles/$(role) markdown;
else
	@for r in $(notdir $(patsubst %/,%,$(wildcard roles/*/))); do \
		aar-doc roles/$$r defaults && \
		aar-doc --output-file REFERENCE.md roles/$$r markdown || exit 1; \
	done
endif

.PHONY: build
build: clean
	ansible-galaxy collection build --output-path build --force

.PHONY: changelog.lint
changelog.lint:
	antsibull-changelog lint

.PHONY: changelog.release
changelog.release:
	antsibull-changelog release

# Prepare a release with `make version v=X.Y.Z`
# Keep `v` literal until the checks pass: make and the shell must not evaluate it
override v := $(value v)
export v
.PHONY: version
version:
ifndef v
	echo "Usage: make version v=X.Y.Z" >&2; exit 1
endif
	set -e; \
	fail() { echo "$$*" >&2; exit 1; }; \
	echo "$$v" | grep -Eqx '[0-9]+\.[0-9]+\.[0-9]+' || fail "Invalid version '$$v'. Usage: make version v=X.Y.Z"; \
	[ -f galaxy.yml ] || fail "No galaxy.yml: run this target in a collection"; \
	! git rev-parse -q --verify "refs/tags/$$v" >/dev/null || fail "Git tag $$v already exists"; \
	! grep -q "^  $$v:" changelogs/changelog.yaml || fail "Release $$v already exists in changelogs/changelog.yaml"; \
	cur=$$(sed -n 's/^version:[[:space:]]*//p' galaxy.yml | sed 's/#.*//' | tr -d "\"' \r"); \
	[ "$$(printf '%s\n' "$$cur" "$$v" | sort -V | head -n1)" = "$$cur" ] || fail "Version $$v is lower than the galaxy.yml version $$cur"; \
	last=$$(git tag -l | grep -Ex '[0-9]+\.[0-9]+\.[0-9]+' | sort -V | tail -n1); \
	[ -z "$$last" ] || [ "$$(printf '%s\n' "$$last" "$$v" | sort -V | tail -n1)" = "$$v" ] || fail "Version $$v is lower than the latest tag $$last"; \
	find changelogs/fragments -name "*.yml" -o -name "*.yaml" 2>/dev/null | grep -q . || fail "No changelog fragment in changelogs/fragments"; \
	! git status --porcelain -- changelogs/fragments | grep -q '^.[^ ]' || fail "Stage or commit the changelog fragments first: changelog.release deletes them"
	$(MAKE) --no-print-directory changelog.lint
	set -e; \
	ns=$$(sed -n 's/^namespace:[[:space:]]*//p' galaxy.yml | tr -d "\"' \r"); \
	name=$$(sed -n 's/^name:[[:space:]]*//p' galaxy.yml | tr -d "\"' \r"); \
	sed -i 's/^version:.*/version: $(v)/' galaxy.yml; \
	if [ -f README.md ]; then \
		sed -i "/ansible-collection-$$name\.git/,+3 s/version: \"[^\"]*\"/version: \"$(v)\"/" README.md; \
		grep -q 'version: "$(v)"' README.md || { echo "Cannot set the version in README.md" >&2; exit 1; }; \
	fi; \
	if [ -f CONTRIBUTING.md ]; then \
		sed -i "s/$$ns-$$name-[0-9.]*\.tar\.gz/$$ns-$$name-$(v).tar.gz/" CONTRIBUTING.md; \
		grep -qF "$$ns-$$name-$(v).tar.gz" CONTRIBUTING.md || { echo "Cannot set the version in CONTRIBUTING.md" >&2; exit 1; }; \
	fi
	$(MAKE) --no-print-directory docs
	$(MAKE) --no-print-directory changelog.release
	echo "Version $(v) prepared. Review 'git diff', commit, then run 'git tag -s $(v) -m $(v)'."
