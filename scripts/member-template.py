"""Makes the spreadsheets that are filled in and uploaded as CSV in Portal > Members, in site/portal/files:
members-template.xlsx for a club, and members-template-state.xlsx for a State, with a Club column first.

Run: python3 scripts/member-template.py   (needs openpyxl)
The headings come from LISTS in site/portal/views/lists.js. The Portal test fails when the two differ.
"""
import datetime as dt
from pathlib import Path
from openpyxl import Workbook
from openpyxl.styles import Alignment, Border, Font, PatternFill, Side
from openpyxl.utils import get_column_letter
from openpyxl.worksheet.datavalidation import DataValidation

OUT = Path(__file__).resolve().parent.parent / "site/portal/files"
ROWS = 300  # the most the Portal takes for one club in one file
TYPES = ["Senior", "Junior", "Family", "Social", "Life", "Affiliate"]

# Heading, width, must it be filled in, kind of cell, what to enter, example. Kinds: (shortest, longest) text, "date", "past" date, or a list.
CLUB = ("Club", 30, "Yes", (2, 160), "The club's name, short name or web name, as the Portal shows it. A row for each club the person belongs to.", "Sampleville Radio Yacht Club")
PERSON = ("Person", 10, "", (1, 20), "Only for someone in more than one club: a row for each club, with the same number here on each. Any number that no one else in the file has.", "1")
COLUMNS = [
    ("Member number", 16, "", (1, 60), "Your club's own number for the member, if you use one. It is the surest way to find the same person next time.", "0142"),
    ("Given name", 18, "Yes", (1, 80), "The member's given name.", "Alex"),
    ("Family name", 18, "Yes", (1, 80), "The member's family name.", "Sample"),
    ("Membership", 14, "", TYPES, "Pick from the list. Empty means Senior for a new member.", "Junior"),
    ("Paid", 8, "", ["Yes", "No"], "Yes once the club has this season's fee. Empty means No for a new member.", "Yes"),
    ("Paid on", 13, "", "date", "The day the fee was paid.", dt.date(2026, 7, 14)),
    ("ARYA number", 15, "", (1, 20), "The member's ARYA number, if they have one. Letters, numbers and dashes only.", "A1234"),
    ("Date of birth", 14, "", "past", "Needed to tell people with the same name apart, and to know who is under 18.", dt.date(2013, 4, 10)),
    ("Email", 32, "", (5, 254), "One address. A family can share one.", "sample.family@example.com"),
    ("Phone", 18, "", (6, 30), "With the 0 at the front, or +61.", "0400 000 001"),
    ("Address", 40, "", (3, 300), "Postal address, all in one cell.", "1 Example Street, Sampleville NSW 2000"),
    ("Parent or guardian", 24, "Under 18", (2, 160), "Full name of a parent or guardian, for a member under 18.", "Sam Sample"),
    ("Parent or guardian's email", 32, "Under 18", (5, 254), "The parent or guardian signs in with this address to see the junior's record.", "sample.family@example.com"),
    ("Parent or guardian's phone", 26, "Under 18", (6, 30), "With the 0 at the front, or +61.", "0400 000 002"),
    ("Home club", 26, "", (2, 160), "Only when the member's home club is another club in your State. Use its name as the Portal shows it. Empty means your club.", ""),
]
CLUB_STEPS = [
    "Fill in the Members sheet, one row for each person. A family has a row for each member. Do not change the headings.",
    "Leave a cell empty when you do not know. An empty cell never clears what the Portal already holds.",
    f"One file takes up to {ROWS} members. Split a longer list into two files.",
    "Click the Members sheet, then save it as CSV. Excel: File > Save As > CSV UTF-8 (Comma delimited). Google Sheets: File > Download > Comma-separated values.",
    "In the Portal, open Members, choose the season, then Upload a list and choose the CSV file.",
    "Check what each row does, then press Save. Nothing is saved before that, and you can undo the upload for 7 days.",
    "The file has personal details. Do not email it, and delete it when the upload is done.",
]
STATE_STEPS = CLUB_STEPS[:]
STATE_STEPS[0] = "Fill in the Members sheet, one row for each person, with their club in the first column. A family has a row for each member. Do not change the headings."
STATE_STEPS[2] = f"One file takes up to {ROWS} members of each club."
STATE_STEPS[4] = "In the Portal, open your State's Members, choose the season, then Upload a list and choose the CSV file."
STATE_STEPS[5] = "Check what each row does, then press Save. Nothing is saved before that. For 7 days, each club's part can be undone on that club's Members screen."
FONT, NAVY, GOLD = "Arial", "1F3A5F", "FFF2CC"
line = Border(bottom=Side(style="thin", color="BFC7D1"))
head = lambda c, needed=False: (setattr(c, "font", Font(name=FONT, bold=True, color=NAVY if needed else "FFFFFF")), setattr(c, "fill", PatternFill("solid", fgColor=GOLD if needed else NAVY)), setattr(c, "alignment", Alignment(vertical="center", wrap_text=True)))
is_date = lambda kind: kind in ("date", "past")


def check(kind, name, help_text):
    """The rule for a column's cells, with the help that shows when one is picked."""
    if isinstance(kind, list):
        rule, error = DataValidation(type="list", formula1=f'"{",".join(kind)}"'), f"Pick one of: {', '.join(kind)}."
    elif is_date(kind):
        rule = DataValidation(type="date", operator="between", formula1="DATE(1900,1,2)", formula2="TODAY()" if kind == "past" else "DATE(2100,1,1)")
        error = "Enter a date like 10/4/2027." if kind == "date" else "Enter a date like 10/4/1970, not in the future."
    else:
        rule, error = DataValidation(type="textLength", operator="between", formula1=str(kind[0]), formula2=str(kind[1])), f"Use {kind[0]} to {kind[1]} characters."
    rule.allow_blank, rule.showErrorMessage, rule.showInputMessage = True, True, True
    rule.errorTitle, rule.error, rule.promptTitle, rule.prompt = name[:32], error, name[:32], help_text[:255]
    return rule


def grid(ws, columns, rules, last):
    """Headings, widths and cell formats. Formats go on whole columns, so that empty rows stay out of the CSV file."""
    for i, (name, width, needed, kind, help_text, _) in enumerate(columns, 1):
        col = get_column_letter(i)
        head(ws.cell(1, i, name), needed == "Yes")
        ws.column_dimensions[col].width = width
        ws.column_dimensions[col].font = Font(name=FONT)
        ws.column_dimensions[col].number_format = "yyyy-mm-dd" if is_date(kind) else "@"
        if rules:
            rule = check(kind, name, help_text)
            rule.add(f"{col}2:{col}{last}")
            ws.add_data_validation(rule)
    ws.row_dimensions[1].height = 32
    ws.freeze_panes = f"{get_column_letter(len(columns) - len(COLUMNS) + 4)}2"


def workbook(name, columns, steps, last):
    wb = Workbook()
    members = wb.active
    members.title = "Members"
    grid(members, columns, True, last)

    guide = wb.create_sheet("How to fill it in")
    guide.column_dimensions["A"].width, guide.column_dimensions["B"].width, guide.column_dimensions["C"].width, guide.column_dimensions["D"].width = 28, 14, 78, 40
    guide["A1"] = "Members to upload to the RYA Portal"
    guide["A1"].font = Font(name=FONT, bold=True, size=14, color=NAVY)
    for n, step in enumerate(steps, 1):
        guide.cell(n + 2, 1, f"Step {n}").font = Font(name=FONT, bold=True)
        guide.cell(n + 2, 2, step).font = Font(name=FONT)
        guide.merge_cells(start_row=n + 2, start_column=2, end_row=n + 2, end_column=4)
        guide.cell(n + 2, 2).alignment, guide.cell(n + 2, 1).alignment = Alignment(wrap_text=True, vertical="top"), Alignment(vertical="top")
        guide.row_dimensions[n + 2].height = 30
    top = len(steps) + 4
    for i, t in enumerate(["Column", "Needed", "What to enter", "Example"], 1):
        head(guide.cell(top, i, t))
    for r, (field, _, needed, kind, help_text, example) in enumerate(columns, top + 1):
        for i, v in enumerate([field, needed or "If known", help_text, example], 1):
            c = guide.cell(r, i, v)
            c.font, c.alignment, c.border = Font(name=FONT, bold=i == 1), Alignment(wrap_text=True, vertical="top", horizontal="left"), line
            if i == 4: c.number_format = "yyyy-mm-dd" if is_date(kind) else "@"
            if needed == "Yes" and i < 3: c.fill = PatternFill("solid", fgColor=GOLD)
        guide.row_dimensions[r].height = 30

    sample = wb.create_sheet("Example")
    grid(sample, columns, False, last)
    for r, given in enumerate(["Alex", "Sam"], 2):
        for i, (field, _, _, kind, _, example) in enumerate(columns, 1):
            v = example if given == "Alex" else {"Member number": "0143", "Given name": "Sam", "Membership": "Family", "ARYA number": "", "Date of birth": dt.date(1980, 2, 1), "Phone": "0400 000 002"}.get(field, "" if field.startswith("Parent") else example)
            c = sample.cell(r, i, v or None)
            c.font, c.number_format, c.alignment = Font(name=FONT), "yyyy-mm-dd" if is_date(kind) else "@", Alignment(horizontal="left")

    for ws in wb:
        ws.page_setup.orientation, ws.page_setup.fitToWidth, ws.page_setup.fitToHeight, ws.sheet_properties.pageSetUpPr.fitToPage = "landscape", 1, 0, True
    wb.properties.creator, wb.properties.title = "RYA Portal", "Members to upload"
    wb.properties.created = wb.properties.modified = dt.datetime(2026, 12, 31)
    wb.save(OUT / name)
    print(f"Wrote {OUT / name}")


OUT.mkdir(parents=True, exist_ok=True)
workbook("members-template.xlsx", COLUMNS, CLUB_STEPS, ROWS + 1)
HOME = tuple("Only when the member's home club is not the club in the first column. Use its name as the Portal shows it." if i == 4 else v for i, v in enumerate(COLUMNS[-1]))
workbook("members-template-state.xlsx", [CLUB, PERSON, *COLUMNS[:-1], HOME], STATE_STEPS, 3001)
