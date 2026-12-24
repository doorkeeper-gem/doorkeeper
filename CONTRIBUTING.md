# Contributing

We love pull requests from everyone. By participating in this project, you agree
to abide by the [code of conduct](CODE_OF_CONDUCT.md).

Fork, then clone the repo:

    git clone git@github.com:your-username/doorkeeper.git

### AI coding assistants

Edit shared instructions in [AGENTS.md](AGENTS.md) and skills in
[`.agents/skills/`](.agents/skills/). Codex reads this directory directly.
Claude Code, Kiro and GitHub Copilot have relative symlinks to it under
`.claude/skills`, `.kiro/skills` and `.github/skills`. Use a checkout with
symlinks enabled so these paths resolve.

Each skill needs a `SKILL.md` with a YAML `name` matching its directory and
a `description` explaining when to use it. After adding a skill, check that
`copilot skill list` shows it once under project skills.

### Docker Setup

Build the container image with: `docker build --pull -t doorkeeper:test .`
Run the tests with: `docker run -it --rm doorkeeper:test`

### Local Setup

* Set up Ruby dependencies via Bundler

      bundle install

* Make sure the tests pass:

      rake spec

* Make your changes.
* Write tests.
* Follow our [style guides](.rubocop.yml).
* Make the tests pass:

      rake spec

* Add notes about your changes to the `CHANGELOG.md` file.

* Write a [good commit message][commit].
* Push to your fork.
* [Submit a pull request][pr].

[commit]: http://tbaggery.com/2008/04/19/a-note-about-git-commit-messages.html
[pr]: https://github.com/doorkeeper-gem/doorkeeper/compare/

* If [Rubocop] catches style violations, fix them. If our bot suggested changes — please add them.

* Wait for us. We try to at least comment on pull requests within one business day.
* We may suggest changes.
* Please, squash your commits to a single one if you introduced a new changes or pushed more than
one commit. Let's keep the history clean.

Thank you for your contribution! :handshake:
