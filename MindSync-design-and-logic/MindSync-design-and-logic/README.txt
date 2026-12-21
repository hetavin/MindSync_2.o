MindSync: design and logic
18 December 2026

UI-design.pdf
  Every screen of the MindSync app: phone and computer, light and dark.
  108 screens on 49 pages, with a contents page and PDF bookmarks.
  The screens are a design preview with placeholder emails and device names.

logic/execution-engine-design.md
  The full design document: the engine, the policy gate and approvals, the
  learning loop, teach once, lookups with Google, the Flutter and Python apps,
  remote devices, accounts and data isolation, and remote files (browse and
  transfer). It has 21 Mermaid graphs. They show in GitHub, GitLab and the
  VS Code Markdown preview.

logic/execution_engine.py
  The reference engine in Python, standard library only. Run the demo with:
  python execution_engine.py

logic/diagrams/
  The source of each Mermaid graph in the document, one .mmd file per graph.

Not included: the MindSync thin NLU package (the .whl file).
