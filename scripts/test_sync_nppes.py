"""
python -m unittest scripts/test_sync_nppes.py

A clinic marked closed (clinic_closed.sql) has to stay closed and stay off the
site however many times the monthly NPPES sync runs. These tests run the real
main() against a three-row fake registry file with every network call replaced,
and check what it tried to write.
"""
import os
import sys
import unittest
from unittest import mock

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import sync_nppes as sync  # noqa: E402

PAIN = "208VP0000X"


def existing(npi, name, phone, zip_, closed=False, primary_npi=None, **kw):
    row = {
        "npi": npi, "slug": f"tn-knoxville-{npi}", "name": name,
        "address_1": "1 Main St", "address_2": "", "city": "Knoxville", "state": "TN",
        "postal_code": zip_, "country": "US", "phone": phone, "fax": "",
        "primary_taxonomy_code": PAIN, "primary_taxonomy_desc": "",
        "all_taxonomy_codes": PAIN, "provider_credentials": "",
        "authorized_official_name": "", "authorized_official_title": "",
        "authorized_official_phone": "", "parent_organization": "",
        "organizational_subpart": "N", "nppes_last_updated": "2026-01-01",
        "zone_slug": "knoxville-tn", "zone_name": "Knoxville, TN",
        "primary_npi": primary_npi, "enumeration_type": "NPI-2",
        "nppes_active": True, "closed": closed,
    }
    row.update(kw)
    return row


def nppes(npi, name, phone, zip_, addr="1 MAIN ST", pain=True):
    return {
        "NPI": str(npi), "Entity Type Code": "2",
        "Provider Organization Name (Legal Business Name)": name,
        "Provider First Line Business Practice Location Address": addr,
        "Provider Business Practice Location Address City Name": "KNOXVILLE",
        "Provider Business Practice Location Address State Name": "TN",
        "Provider Business Practice Location Address Postal Code": zip_,
        "Provider Business Practice Location Address Telephone Number": phone,
        "Healthcare Provider Taxonomy Code_1": PAIN if pain else "207Q00000X",
        "Healthcare Provider Primary Taxonomy Switch_1": "Y",
        "Last Update Date": "12/01/2026",
    }


def run(existing_rows, file_rows):
    """Run main() offline. Returns (patches, inserted_rows)."""
    patches, inserted = [], []
    with mock.patch.object(sync, "SUPABASE_URL", "https://x.supabase.co"), \
         mock.patch.object(sync, "SERVICE_KEY", "k"), \
         mock.patch.object(sync, "DRY_RUN", False), \
         mock.patch.object(sync, "DEPLOY_HOOK", ""), \
         mock.patch.object(sync, "fetch_existing", lambda: existing_rows), \
         mock.patch.object(sync, "find_monthly_zip_url", lambda: "u"), \
         mock.patch.object(sync, "download", lambda u: "z"), \
         mock.patch.object(sync, "iter_nppes_rows", lambda z: iter(file_rows)), \
         mock.patch.object(sync, "patch_clinic", lambda npi, f: patches.append((str(npi), f))), \
         mock.patch.object(sync, "insert_clinics", lambda rows: inserted.extend(rows)), \
         mock.patch.dict(os.environ, {"GITHUB_STEP_SUMMARY": ""}):
        sync.main()
    return patches, inserted


OMEGA = 1003233743
OPEN = 1111111111


class ClosedClinics(unittest.TestCase):
    def test_closed_clinic_with_registry_changes_is_not_touched(self):
        # NPPES still lists Omega, with a new name and phone. An open clinic
        # with the same kind of change IS updated, which proves the fake file
        # would have produced a write.
        patches, inserted = run(
            [existing(OMEGA, "Omega Pain Management, PC", "865-337-5137", "37909", closed=True),
             existing(OPEN, "Open Clinic", "865-555-0100", "37919")],
            [nppes(OMEGA, "OMEGA PAIN RENAMED", "8650000000", "37909"),
             nppes(OPEN, "OPEN CLINIC RENAMED", "8655550100", "37919")],
        )
        self.assertEqual([n for n, _ in patches], [str(OPEN)])
        self.assertEqual(inserted, [])

    def test_closed_clinic_that_vanished_or_lost_its_taxonomy_is_not_flagged(self):
        gone = existing(OMEGA, "Omega", "865-337-5137", "37909", closed=True)
        other = existing(2222222222, "Other", "865-555-0199", "37921", closed=True)
        patches, _ = run([gone, other], [nppes(2222222222, "OTHER", "8655550199", "37921", pain=False)])
        self.assertEqual(patches, [])

    def test_folded_duplicate_of_a_closed_primary_is_left_alone_too(self):
        dup = existing(3333333333, "Omega Dup", "865-337-5137", "37909", primary_npi=OMEGA)
        patches, _ = run(
            [existing(OMEGA, "Omega", "865-337-5137", "37909", closed=True), dup],
            [nppes(3333333333, "OMEGA DUP RENAMED", "8653375137", "37909")],
        )
        self.assertEqual(patches, [])

    def test_new_npi_on_a_closed_clinics_phone_and_zip_is_held_back(self):
        _, inserted = run(
            [existing(OMEGA, "Omega", "865-337-5137", "37909", closed=True)],
            [nppes(4444444444, "OMEGA PAIN MANAGEMENT II", "8653375137", "379092719", addr="9 NEW RD")],
        )
        self.assertEqual(inserted, [])

    def test_new_clinic_at_a_closed_clinics_old_address_is_its_own_listing(self):
        # A different practice moved into the suite: different phone. It must be
        # inserted as its own primary, not folded into (and hidden with) Omega.
        _, inserted = run(
            [existing(OMEGA, "Omega", "865-337-5137", "37909", closed=True)],
            [nppes(5555555555, "NEW TENANT PAIN CARE", "8659990000", "37909")],
        )
        self.assertEqual(len(inserted), 1)
        self.assertEqual(inserted[0]["primary_npi"], 5555555555)

    def test_no_payload_can_carry_the_closed_columns(self):
        self.assertEqual(
            sync.guard_fields({"name": "X", "closed": False, "closed_at": None, "closed_reason": None}),
            {"name": "X"},
        )
        _, inserted = run([existing(OPEN, "Open", "865-555-0100", "37919")],
                          [nppes(6666666666, "BRAND NEW", "8651112222", "37922", addr="5 ELM ST")])
        self.assertEqual(len(inserted), 1)
        self.assertFalse(set(inserted[0]) & set(sync.CLOSED_FIELDS))

    def test_every_update_is_sent_with_closed_is_false(self):
        # The database-side stop: a PATCH filtered on closed=is.false matches
        # no row when the clinic is closed, whatever the code above it decided.
        with mock.patch.object(sync, "DRY_RUN", False), \
             mock.patch.object(sync.S, "patch") as p:
            p.return_value.status_code = 204
            sync.patch_clinic(OMEGA, {"name": "X", "closed": False})
        kwargs = p.call_args.kwargs
        self.assertEqual(kwargs["params"], {"npi": f"eq.{OMEGA}", "closed": "is.false"})
        self.assertNotIn("closed", kwargs["data"])


if __name__ == "__main__":
    unittest.main()
