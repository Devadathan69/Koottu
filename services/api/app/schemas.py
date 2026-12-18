import re
import unicodedata
from datetime import date, datetime
from decimal import Decimal
from typing import Annotated, Literal
from pydantic import BaseModel, BeforeValidator, ConfigDict, Field, StringConstraints, model_validator

Text = Annotated[str, StringConstraints(strip_whitespace=True, min_length=1, max_length=600)]
Email = Annotated[
    str,
    StringConstraints(
        strip_whitespace=True,
        to_lower=True,
        pattern=r"^[^\s@]+@[^\s@]+\.[^\s@]+$",
        max_length=254,
    ),
]
Contact = Annotated[
    str,
    StringConstraints(
        strip_whitespace=True,
        to_lower=True,
        pattern=r"^(?:[^\s@]+@[^\s@]+\.[^\s@]+|\+[1-9][0-9]{7,14})$",
        max_length=254,
    ),
]
LOCAL_DIGITS = str.maketrans({
    ch: str(unicodedata.decimal(ch))
    for ch in "൦൧൨൩൪൫൬൭൮൯०१२३४५६७८९௦௧௨௩௪௫௬௭௮௯೦೧೨೩೪೫೬೭೮೯౦౧౨౩౪౫౬౭౮౯"
})


def normalize_buyer_contact(value):
    """Match India-only mobile entry while keeping verified international buyers."""
    if not isinstance(value, str):
        return value
    value = value.strip()
    if "@" in value:
        if "," in value or ";" in value:
            raise ValueError("Provide one buyer contact.")
        return value
    number = value.translate(LOCAL_DIGITS)
    if number.startswith("+") and not number.startswith("+91"):
        # Keep existing E.164 contacts. They are still validated by Contact.
        return number
    if len(number) > 254 or not re.fullmatch(r"[+(0-9][0-9() \t\u00a0-]*[0-9)]", number):
        raise ValueError("Invalid mobile number.")
    compact = re.sub(r"[()\s-]", "", number)
    match = re.fullmatch(r"(?:\+?91|0)?([6-9][0-9]{9})", compact)
    if not match:
        raise ValueError("Invalid mobile number.")
    return "+91" + match[1]


BuyerContact = Annotated[Contact, BeforeValidator(normalize_buyer_contact)]
Qty = Annotated[int, Field(strict=True, gt=0, le=10000000)]
Money = Annotated[int, Field(strict=True, ge=0, le=10**12)]
PosMoney = Annotated[int, Field(strict=True, gt=0, le=10**12)]
Locale = Literal["en", "ml", "hi", "ta", "kn", "te"]
Op = Annotated[str, StringConstraints(strip_whitespace=True, min_length=1, max_length=60)]
BusinessType = Annotated[str, StringConstraints(strip_whitespace=True, min_length=1, max_length=80)]
IntakeBusiness = Literal["food", "bags", "other"]
ClockTime = Annotated[str, StringConstraints(pattern=r"^(?:[01][0-9]|2[0-3]):[0-5][0-9]$")]


def explicit_yes(value):
    # Literal[True] by itself also accepts the JSON number 1.
    if value is not True:
        raise ValueError("Explicit confirmation required.")
    return value


def calendar_day(value):
    # Numeric values would otherwise be interpreted as Unix timestamps.
    if type(value) is date:
        return value
    if not isinstance(value, str) or not re.fullmatch(r"[0-9]{4}-[0-9]{2}-[0-9]{2}", value):
        raise ValueError("Use a calendar date in YYYY-MM-DD format.")
    return value


Confirmation = Annotated[Literal[True], BeforeValidator(explicit_yes)]
Day = Annotated[date, BeforeValidator(calendar_day)]
Revision = Annotated[int, Field(strict=True, gt=0)]
Measurement = Annotated[str, StringConstraints(strip_whitespace=True, min_length=1, max_length=80)]
Consumption = Annotated[Decimal, Field(gt=0, max_digits=12, decimal_places=4)]


class Body(BaseModel):
    model_config = ConfigDict(extra="forbid", str_strip_whitespace=True)


class Version(Body):
    expected_version: Revision


class WorkPlanPhases(Body):
    phases: list[Annotated[list[Op], Field(min_length=1, max_length=16)]] = Field(
        min_length=1, max_length=16
    )
    bottleneck: Op

    @model_validator(mode="after")
    def validate_tasks(self):
        steps = [task for phase in self.phases for task in phase]
        names = {
            unicodedata.normalize("NFC", " ".join(task.split())).casefold()
            for task in steps
        }
        if (
            len(steps) > 16 or len(names) != len(steps)
            or len(self.phases[-1]) != 1 or self.bottleneck not in steps
            or any(re.search(r"[\x00-\x1f\x7f-\x9f\u2028\u2029]", task) for task in steps)
        ):
            raise ValueError("Use distinct tasks, one final operation and one limiting task.")
        return self


class WorkPlan(WorkPlanPhases, Version):
    pass


class Login(Body):
    email: Email
    password: str = Field(min_length=1, max_length=128)


class GroupCreate(Body):
    name: Text
    production_type: Text
    # Keep the serialization of older group-creation requests for command retries.
    business_type: BusinessType | None = Field(default=None, exclude_if=lambda value: value is None)
    steps: list[Op] = Field(
        default_factory=lambda: ["prepare", "produce", "pack", "deliver"],
        min_length=1,
        max_length=16,
    )
    bottleneck: Op | None = None

    @model_validator(mode="after")
    def distinct_steps(self):
        if len(set(self.steps)) != len(self.steps) or (
            self.bottleneck and self.bottleneck not in self.steps
        ):
            raise ValueError("Review the ordered stages and the limiting operation.")
        return self


class GroupBusinessType(Body):
    business_type: BusinessType | None


class Invite(Body):
    email: Contact
    role: Literal["member", "operator", "leader"] = "member"
    # Older clients create a shareable link. Keep their command fingerprints unchanged.
    delivery: Literal["email", "whatsapp"] | None = Field(
        default=None, exclude_if=lambda value: value is None
    )


class InviteToken(Body):
    token: Text


class JoinRequest(InviteToken):
    expected_contact: Contact | None = None


class JoinReview(Body):
    decision: Literal["approve", "decline"]


class Join(InviteToken):
    decision: Literal["accept", "decline"]


class Preferences(Body):
    locale: Locale | None = None
    notify: bool = Field(default=False, strict=True)
    quiet_start: int = Field(default=21, ge=0, le=23, strict=True)
    quiet_end: int = Field(default=8, ge=0, le=23, strict=True)
    timezone: str = Field(default="Asia/Kolkata", min_length=1, max_length=100)


class Policy(Body):
    kind: Literal["piece", "task", "surplus"]
    weights: dict[str, Qty] = {}
    negative_surplus: Literal["hold_for_review"] = "hold_for_review"


class EditDraft(Version):
    title: Text
    source: str = Field(max_length=12000)


class Extract(Version):
    language: Locale = "en"


class Fields(Body):
    product: Text
    buyer_name: Text
    buyer_email: BuyerContact
    quantity: Qty
    unit: Text
    unit_price_paise: PosMoney
    due: Day
    advance_paise: Money | None = None
    material: Text
    dimensions: Text
    finish: Text
    criteria: Text
    sample_required: bool = Field(default=True, strict=True)
    payment_terms: Text


class Confirm(Version):
    fields: Fields
    critical_fields_reviewed: Confirmation


class GuidedAnswers(Body):
    buyer_name: Text | None = None
    buyer_email: BuyerContact | None = None
    product: Text | None = None
    quantity: Qty | None = None
    unit: Text | None = None
    price_paise: PosMoney | None = None
    price_basis: Literal["unit", "total"] | None = None
    price_status: Literal["quoted", "agreed"] | None = None
    due: Day | None = None
    advance_paise: Money | None = None
    payment_terms: Text | None = None
    delivery_method: Literal["delivery", "pickup"] | None = None
    due_time: ClockTime | None = None
    packaging: Text | None = None
    dietary_notes: Text | None = None
    material: Text | None = None
    dimensions: Text | None = None
    finish: Text | None = None
    criteria: Text | None = None
    sample_required: Annotated[bool, Field(strict=True)] | None = None


class GuidedTurn(Body):
    business_type: IntakeBusiness
    question: Annotated[str, StringConstraints(pattern=r"^[a-z_]{1,24}$")]
    reply: Annotated[str, StringConstraints(min_length=1, max_length=1600)]
    answers: GuidedAnswers = Field(default_factory=GuidedAnswers)
    language: Locale = "en"


class GuidedReview(Body):
    business_type: IntakeBusiness
    answers: GuidedAnswers


class ReviewedIntake(Body):
    critical_fields_reviewed: Confirmation
    fields: Fields | None = None
    guided: GuidedReview | None = None

    @model_validator(mode="after")
    def one_specification(self):
        if (self.fields is None) == (self.guided is None):
            raise ValueError("Submit one reviewed specification.")
        return self


class Draft(Body):
    title: Text
    source: str = Field(default="", max_length=12000)
    media_id: str | None = None
    # Older clients can replay the original draft command with its original fingerprint.
    reviewed: ReviewedIntake | None = Field(default=None, exclude_if=lambda value: value is None)


class IntakePreview(Body):
    source: Annotated[str, StringConstraints(min_length=1, max_length=12000)]
    language: Locale = "en"


class Line(Body):
    category: Literal[
        "material",
        "labour",
        "setup",
        "inspection",
        "packing",
        "transport",
        "coordination",
        "other",
    ]
    label: Text
    quantity: Consumption
    unit: Text
    unit_price_paise: Money | None = None
    waste_percent: Annotated[Decimal, Field(ge=0, le=100)] = Decimal(0)
    provenance: Literal["measured", "estimated", "missing"]
    sample_id: str | None = None
    measurement: Measurement | None = None

    @model_validator(mode="after")
    def known_rate(self):
        if (self.unit_price_paise is None) != (self.provenance == "missing"):
            raise ValueError("Missing inputs must be marked missing.")
        return self


class Costing(Version):
    replaces: str | None = None
    offered_price_paise: PosMoney | None = None
    lines: list[Line] = Field(min_length=1, max_length=100)
    target_margin: Annotated[Decimal, Field(ge=0, lt=1)] | None = None


class Plan(Version):
    opening_cash_paise: Money | None = None
    promised_advance_paise: Money | None = None
    material_due_paise: Money | None = None
    material_ready: bool | None = Field(default=None, strict=True)
    equipment_ready: bool | None = Field(default=None, strict=True)
    deadline_checked: bool | None = Field(default=None, strict=True)


class Available(Body):
    day: Day
    capacity: Money
    skills: list[Op] = Field(min_length=1, max_length=5)


class BatchSplit(Version):
    batch_id: Text
    quantity: Qty
    name: Text
    remaining_name: Text


class Assign(Version):
    batch_id: str | None = None
    member_id: Text
    operation: Op
    quantity: Qty
    due: Day
    rate_paise: Money
    expected_pay_kind: Literal["piece", "task", "surplus"] | None = Field(
        default=None, exclude_if=lambda value: value is None
    )


class Respond(Body):
    revision: Revision
    decision: Literal["accept", "decline", "counter"]
    counter: Qty | None = None

    @model_validator(mode="after")
    def counter_quantity(self):
        if (self.decision == "counter") != (self.counter is not None):
            raise ValueError("A counter needs a quantity.")
        return self


class Sample(Version):
    decision: Literal["accepted", "rejected"]
    criteria: Text
    media_id: str | None = None
    observations: dict[Measurement, Consumption] = Field(default_factory=dict, max_length=12)


class Progress(Body):
    event_id: Annotated[
        str,
        StringConstraints(
            to_lower=True, pattern=r"^[a-fA-F0-9]{8}-(?:[a-fA-F0-9]{4}-){3}[a-fA-F0-9]{12}$"
        ),
    ]
    assignment_id: Text
    revision: Revision
    delta: Qty
    occurred_at: datetime

    @model_validator(mode="after")
    def offset_required(self):
        if self.occurred_at.tzinfo is None:
            raise ValueError("Include a timezone offset.")
        return self


class Inspect(Version):
    progress_id: Text
    accepted: Money
    rejected: Money
    criteria: Text


class Amendment(Version):
    request: Text


class Analyze(Version):
    batch_ids: list[str] | None = Field(default=None, min_length=1, max_length=120)
    proposed_material: Text | None = None
    proposed_dimensions: Text | None = None
    proposed_criteria: Text | None = None
    proposed_payment_terms: Text | None = None
    available_extra_minutes: int | None = Field(default=None, ge=0, strict=True)
    cash_available_paise: Money | None = None
    proposed_finish: Text
    affected_quantity: Qty
    material_per_unit_paise: Money
    labour_per_unit_paise: Money
    minutes_per_unit: int = Field(ge=0, le=10000000, strict=True)
    revised_due: Day
    handling: Literal["alter", "reuse", "remake"]
    counts_confirmed: Confirmation
    rates_confirmed: Confirmation


class Decision(Body):
    revision: Revision
    decision: Literal["approve", "decline"]


class ReviewLink(Version):
    subject: Literal["quote", "change", "delivery", "sample", "status"]
    change_id: str | None = None


class BuyerDecision(Decision):
    token: Text
    message: str = Field(default="", max_length=600)


class BuyerMessage(Body):
    token: Text
    message: Text
    kind: Literal["message", "change_request"] = "message"


class Correction(Body):
    order_id: Text
    source: Text
    reason: Text


class Resolve(Body):
    adjustment_paise: int = Field(strict=True, ge=-(10**12), le=10**12)
    reason: Text


class Payment(Version):
    paid_on: Day | None = Field(default=None, exclude_if=lambda value: value is None)
    direction: Literal["buyer_receipt", "member_payment"]
    member_id: Text | None = None
    amount_paise: PosMoney
    status: Literal["proposed", "approved", "initiated", "failed", "unknown", "confirmed"]
    evidence: str | None = Field(default=None, max_length=400)
    reviewed: bool = Field(default=False, strict=True)
    method: Literal["cash", "bank", "upi", "other"] | None = None

    @model_validator(mode="after")
    def evidence_check(self):
        if self.paid_on and not self.reviewed:
            raise ValueError("Review the dated payment before recording it.")
        if self.status == "confirmed" and (not self.reviewed or not self.evidence):
            raise ValueError("A confirmed payment requires reviewed evidence.")
        if (self.direction == "member_payment") != (self.member_id is not None):
            raise ValueError("Choose a member for member payments only.")
        return self


class Settlement(Version):
    actual_cost_paise: Money | None = None
    reviewed_costs: bool = Field(default=False, strict=True)


class Evidence(Body):
    basis: Literal["recipient", "bank_statement", "cash_witness"] | None = None
    evidence: Text
    reviewed: Confirmation
    outcome: Literal["confirmed", "failed"]


class Assisted(Body):
    participant_id: Text
    scope: list[Literal["order_draft", "progress_draft", "account_explanation"]] = Field(
        min_length=1, max_length=3
    )
    minutes: int = Field(ge=1, le=30, strict=True)


class Consent(Body):
    decision: Literal["allow", "decline", "end"]


class AssistedDraft(Body):
    purpose: Literal["order_draft", "progress_draft"]
    text: Text


class Device(Body):
    token: Text


class Speak(Body):
    text: str = Field(min_length=1, max_length=1400)
    language: Locale


class Sync(Body):
    batch_id: Text
    progress: Progress


class MediaIntent(Body):
    mime: Literal[
        "audio/wav",
        "audio/webm",
        "audio/mp4",
        "image/png",
        "image/jpeg",
        "application/pdf",
    ]
    size: int = Field(gt=0, le=5 * 1024 * 1024, strict=True)


class Transcribe(Body):
    media_id: Text
    language: Locale


class RetainTerms(Version):
    reason: Text
    safety_reviewed: bool = Field(strict=True)


class ProfileConsent(Body):
    name: Text
    version: Literal["pilot-1"]
    agree: Confirmation
    # Omit an absent language from older clients' command fingerprints.
    locale: Locale | None = Field(default=None, exclude_if=lambda value: value is None)


class Removal(Body):
    confirm: Confirmation


class MembershipEdit(Body):
    status: Literal["remove", "leave"]


class ToolMessage(Body):
    message: str = Field(min_length=1, max_length=4000)
    subject_id: str | None = None
    language: Locale = "en"
