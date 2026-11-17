
import json
import random
import subprocess
from datetime import date, timedelta
from pathlib import Path

ORG = "project"
PREFIX = "HESQA26"
RECORD_TYPE_ID = "012gK000006TktdQAC"

random.seed(2026)

STAGES = (
    ["Qualification"] * 4
    + ["Needs Analysis"] * 4
    + ["Value Proposition"] * 3
    + ["Id. Decision Makers"] * 3
    + ["Perception Analysis"] * 2
    + ["Proposal/Price Quote"] * 4
    + ["Negotiation/Review"] * 4
    + ["Closed Won"] * 5
    + ["Closed Lost"] * 3
)

random.shuffle(STAGES)


def sf(*args):
    command = ["sf.cmd", *args, "--target-org", ORG, "--json"]
    result = subprocess.run(
        command,
        capture_output=True,
        text=True,
        check=False
    )

    if result.returncode != 0:
        raise RuntimeError(
            f"Salesforce command failed:\n{result.stderr}\n{result.stdout}"
        )

    data = json.loads(result.stdout)

    if data.get("status") != 0:
        raise RuntimeError(str(data))

    return data["result"]


def query(soql):
    return sf("data", "query", "--query", soql)["records"]


def main():
    accounts = query(
        "SELECT Id, Name, Region__c "
        "FROM Account WHERE Name LIKE 'HESQA26 Customer %' "
        "ORDER BY Name"
    )

    if len(accounts) != 25:
        raise RuntimeError(
            f"Expected 25 seeded Accounts, found {len(accounts)}"
        )

    existing = query(
        "SELECT Id, Name FROM Opportunity "
        "WHERE Name LIKE 'HESQA26 Opportunity %'"
    )

    existing_names = {record["Name"] for record in existing}

    missing_numbers = [
        number
        for number in range(1, 41)
        if f"{PREFIX} Opportunity {number:03d}" not in existing_names
    ]

    if len(missing_numbers) != 32:
        print(
            f"Found {len(missing_numbers)} missing Opportunities. "
            "Continuing with only missing records."
        )

    results = []

    for number in missing_numbers:
        # Stable stage assignment for each Opportunity number.
        stage = STAGES[number % len(STAGES)]

        # Rotate through the 25 existing Accounts.
        account = accounts[(number - 1) % len(accounts)]

        amount = random.randrange(5000, 50001, 500)

        # Historical close dates for closed Opportunities;
        # future dates for open Opportunities.
        if stage in ("Closed Won", "Closed Lost"):
            close_date = date(2026, 8, 1) + timedelta(
                days=random.randint(0, 105)
            )
        else:
            close_date = date(2026, 11, 20) + timedelta(
                days=random.randint(0, 120)
            )

        name = f"{PREFIX} Opportunity {number:03d}"

        values = (
            f'Name="{name}" '
            f"AccountId={account['Id']} "
            f"RecordTypeId={RECORD_TYPE_ID} "
            f'StageName="{stage}" '
            f"Amount={amount} "
            f"CloseDate={close_date.isoformat()}"
        )

        try:
            created = sf(
                "data", "create", "record",
                "--sobject", "Opportunity",
                "--values", values
            )

            results.append({
                "name": name,
                "id": created.get("id"),
                "stage": stage,
                "amount": amount,
                "close_date": close_date.isoformat(),
                "account": account["Name"],
                "region": account["Region__c"],
                "status": "created"
            })

            print(f"CREATED {name} | {stage} | {amount}")

        except Exception as exc:
            results.append({
                "name": name,
                "status": "failed",
                "error": str(exc)
            })
            print(f"FAILED {name}: {exc}")

    output = Path("hes_opportunity_seed_v4_results.json")
    output.write_text(
        json.dumps(results, indent=2),
        encoding="utf-8"
    )

    print("\nCompleted.")
    print(f"Created: {sum(r['status'] == 'created' for r in results)}")
    print(f"Failed: {sum(r['status'] == 'failed' for r in results)}")
    print(f"Results saved to: {output}")


if __name__ == "__main__":
    main()
