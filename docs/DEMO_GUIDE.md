# Demonstrate Koottu

Run `python scripts/demo.py` at the project root. Open the app at `http://localhost:8031/`. Use a separate browser profile for each participant who needs to stay signed in. Signing out clears pending local drafts and cached records for that device. All people, orders, decisions and historical payments in this fixture are synthetic.

| Person | Role | Demo email |
| --- | --- | --- |
| Meera | Group leader | leader@koottu.example |
| Rekha | Member | member@koottu.example |
| Asha | Member | asha@koottu.example |
| Anita | Buyer | buyer@koottu.example |
| Leela | Café operator | operator@koottu.example |

The shared synthetic password is `KoottuDemo26!`. The role screens also offer demo sign-in. The local fixture includes another cooperative for isolation checks.

## A four-minute walkthrough

1. **Hear and correct the order.** As Meera choose **New order**. Record the original request with microphone permission or type it. With configured speech credentials, transcribe it and check the critical fields before confirming. For a credential-free rehearsal enter the words yourself. Show how a mistaken quantity can be corrected while the original evidence remains available.
2. **Explain the funding decision.** Open the seeded **Library Tote Order → Cost & feasibility**. Three hundred bags at ₹100 give ₹30,000 revenue against ₹25,000 estimated costs. The ₹5,000 surplus is an estimate. Materials require ₹15,000, the group has ₹5,000 available, and ₹6,000 has been promised. The current shortfall is ₹10,000. Even if the advance arrives, ₹4,000 is still missing. Confirmed capacity covers 240 bags, leaving 60 unresolved.
3. **Show the late request.** Open **College Bag Order → Change Ripple**. This is a different order, already 100 bags through inspection. Anita requests zippers for the remaining 200. The proposed addition is ₹1,600 in materials and ₹1,200 in labour, with 800 extra minutes. The revised order value is ₹32,800. Work on the affected batch stays paused.
4. **Collect decisions.** Open `http://localhost:8031/#/review/demo-zip-review` as Anita. Review the proposed terms and approve. Meera and the affected members each use their own account to review and decide. Reopen the change as Meera and apply the fully approved proposal. Inspect the receipt, retained original batch and new revision. A declined proposal or a silent buyer leaves the change unresolved.
5. **Ask Rekha about her pay.** Open the member account. Forty accepted pieces at ₹30 plus an approved ₹120 adjustment give ₹1,320 earned. ₹1,000 has been confirmed paid. ₹320 is outstanding. Open the breakdown or use read-aloud with a supported voice. A member can flag an error and see a separate correction record.
6. **Show outstanding work.** Open the agent inbox. New assignments, requested approvals, unconfirmed inputs and overdue work can produce persistent tasks. If delivery is unavailable, use the in-app task list. A seeded task is a fixture. A task produced by a command during rehearsal is a live local event.

For the ordinary journey, create a separate small order. Confirm fields and costs, confirm funding and dated availability, obtain buyer approval, collect each offer response, record a human sample decision if required, release production, report and inspect each stage, ask the buyer to confirm delivered output, propose a settlement and approve it. A money entry records what happened through the group's existing payment channel. The executable journey in `services/api/tests/test_journeys.py` supplies the precise input sequence.

## Rehearsal controls

An offline member progress report retains its event ID and specification revision. After returning online choose **Sync** and inspect the resulting status. A conflict needs review. Use the automated stale-approval and duplicate-event cases to demonstrate deterministic failures without changing the shared fixture. For a fresh demo, stop the launcher and rename `.koottu` to a backup name before starting again. Preserve any data you need first.

