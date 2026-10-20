"""Abstract read-side commit/cleanup model for the optional FE PCM ring.

This is NOT RTL simulation, a numerical oracle, or a clock/latency model.
``step`` groups accepted events at one atomic boundary to specify priority;
it does not claim absolute-cycle equivalence with the preload implementation.

The caller validates addresses, burst shape, all 4000 R beats / 16000 PCM
lanes, and word-unpack order. ``last_pcm_lane`` certifies that validation and
the final lane handshake; it accompanies ``pcm_accept`` of offered lane 15999.
This model checks that read ownership closed, but not all preceding counts.
Success permits feature handoff, never an external success/DONE: 505 writes
and the final matching OKAY B remain outside this model.

Normal sample responses are immutable while held. A source-close drain
response is defined zero with the original tag and no synthetic error. It
can only be consumed while core_abort is visible; it is not arithmetic data.

``service_fault`` is an internal ring/load/release diagnostic, possibly before
core START. It defers detail 0x30 until DMA verification, allows discard reads,
and requires real terminal/cleanup for any already offered core command.
The caller arms this event only after the ring's new-generation begin barrier;
the model has no signal-level begin/armed or old-sticky diagnostic detector.
"""

from dataclasses import dataclass, replace
from enum import IntEnum


class Status(IntEnum):
    OK = 0
    ABORTED = 1
    ERROR = 2
    BAD_CONFIG = 3


@dataclass(frozen=True)
class Result:
    status: Status
    detail: int = 0
    address: int = 0


@dataclass(frozen=True)
class ReadBeat:
    rid: int = 0
    last: bool = False
    expected_last: bool = False
    resp: int = 0
    address: int = 0

    def fault(self):
        """Decode a normally owned beat; poison drain never replaces a fault."""
        if self.rid != 0:
            return Result(Status.ERROR, 0x11, self.address)
        if self.last != self.expected_last:
            return Result(Status.ERROR, 0x12, self.address)
        if self.resp != 0:
            return Result(Status.ERROR, 0x13, self.address)
        return None


@dataclass(frozen=True)
class CoreResult:
    status: Status = Status.OK
    epoch: int = 0
    retired: int = 505
    feature_valid: bool = True

    def checked(self, expected_epoch):
        if (self.epoch != expected_epoch or self.status >= Status.ERROR or
                (self.status == Status.OK and
                 (self.retired != 505 or not self.feature_valid))):
            return Result(Status.ERROR, 0x30)
        return Result(Status(self.status))


@dataclass(frozen=True)
class SampleResponse:
    tag: int
    pcm: int
    coeff: int
    error: bool = False
    drain: bool = False


@dataclass(frozen=True)
class PcmLane:
    address: int
    data: int


@dataclass(frozen=True)
class Event:
    start: bool = False
    epoch: int = 0
    abort: bool = False
    service_fault: bool = False
    offer_ar: bool = False
    accepted_ar: bool = False
    r_beat: ReadBeat | None = None
    pcm_offer: PcmLane | None = None
    pcm_accept: bool = False
    last_pcm_lane: bool = False
    core_offer: bool = False
    core_start: bool = False
    core_result: CoreResult | None = None
    core_drained: bool = False
    report_ack: bool = False
    sample_offer: int | None = None
    real_sample_response: SampleResponse | None = None
    make_drain_response: bool = False
    sample_ack: bool = False


@dataclass
class _State:
    active: bool = False
    epoch: int = 0
    ar_offered: bool = False
    read_owned: bool = False
    poisoned: bool = False
    pcm_offered: PcmLane | None = None
    dma_verified: bool = False
    host_cancel: bool = False
    pre_frontier_cancel: bool = False
    dma_fault: Result | None = None
    service_fault: bool = False
    core_offered: bool = False
    core_started: bool = False
    core_owned: bool = False
    tentative_core: Result | None = None
    core_terminal_seen: bool = False
    result: Result | None = None
    result_acked: bool = False
    reports: int = 0
    offered_sample: int | None = None
    held_sample: SampleResponse | None = None


class StreamCommitModel:
    """One job at a time; rejected event groups leave state unchanged.

    ``core_drained`` certifies all core-side memory/arithmetic ownership and
    terminal handshake have drained. It requires observed ``core_result``
    and does NOT bypass tracked sample ownership. A single PCM offer token
    preserves a displayed lane across cancellation; complete lane counts and
    word-unpack order still belong to the caller, not this model.
    """

    def __init__(self):
        self._state = _State()

    @property
    def state(self):
        """Return a detached diagnostic snapshot, not writable model state."""
        return replace(self._state)

    @property
    def busy(self):
        return self._state.active

    @property
    def start_ready(self):
        return not self._state.active

    @property
    def done_valid(self):
        s = self._state
        return s.active and s.result is not None and not s.result_acked

    @property
    def dma_may_issue(self):
        s = self._state
        return (s.active and not s.dma_verified and not s.host_cancel and
                s.dma_fault is None and s.result is None and
                not s.ar_offered and not s.read_owned and s.pcm_offered is None)

    @property
    def source_closed(self):
        s = self._state
        # A ring/service diagnostic closes the normal PCM source and aborts
        # core ownership, but unlike a DMA fault does NOT stop read validation.
        return s.host_cancel or s.dma_fault is not None or s.service_fault

    @property
    def core_abort(self):
        s = self._state
        return self.source_closed and (s.core_offered or s.core_owned)

    @property
    def discard_pcm(self):
        s = self._state
        return (self.source_closed or
                (s.tentative_core is not None and
                 s.tentative_core.status != Status.OK))

    @property
    def ar_requires_ring_credit(self):
        """Normal AR reserves a burst; discard AR must NOT wait for pcm_free.

        A failed core can freeze its release floor while the ring is full.
        Discarded lanes do not occupy/write the ring, so applying its credit
        requirement would deadlock the remaining DMA verification. Capacity
        and burst shape themselves remain outside this commit model.
        """
        return not self.discard_pcm

    @property
    def feature_handoff_ready(self):
        s = self._state
        return (s.active and s.dma_verified and not s.host_cancel and
                s.dma_fault is None and s.result is None and
                s.tentative_core == Result(Status.OK) and
                not s.core_offered and not s.core_owned and
                not s.ar_offered and not s.read_owned and
                s.pcm_offered is None and
                s.offered_sample is None and s.held_sample is None)

    @staticmethod
    def _require(condition, message):
        if not condition:
            raise ValueError(message)

    @staticmethod
    def _publish(s, result):
        if s.result is None:
            s.result = result
            s.reports += 1

    def step(self, event=Event()):
        """Apply one atomic event group, returning a detached state snapshot."""
        self._require(isinstance(event, Event), "step requires Event")
        n = replace(self._state)
        self._apply(n, event)
        self._check(n)
        self._state = n
        return self.state

    def _apply(self, n, e):
        p = self._state
        require = self._require
        if e.start:
            require(not p.active, "START requires all ownership and result ACK drained")
            require(e == Event(start=True, epoch=e.epoch), "START is a separate boundary")
            require(type(e.epoch) is int and 0 <= e.epoch <= 0xffff, "invalid epoch")
            n.__dict__.update(_State(active=True, epoch=e.epoch).__dict__)
            return
        require(p.active, "events require an active job")
        require(not (e.r_beat is not None and
                     (e.last_pcm_lane or e.offer_ar or e.accepted_ar or
                      e.pcm_offer is not None or e.pcm_accept)),
                "R beat cannot share PCM or new-AR boundary")
        require(not (e.last_pcm_lane and (e.offer_ar or e.accepted_ar)),
                "final PCM cannot share new-AR boundary")
        require(not (e.offer_ar and e.accepted_ar), "AR offer must precede acceptance")
        require(not (e.pcm_offer is not None and e.pcm_accept),
                "PCM offer must precede acceptance")
        require(not (e.core_offer and e.core_start), "core offer must precede acceptance")
        require(not (e.core_start and (e.core_result is not None or e.core_drained)),
                "core start must precede its terminal/cleanup")
        require(not (e.core_result is not None and e.sample_offer is not None),
                "core terminal cannot coincide with a new sample offer")
        sample_events = (e.sample_offer is not None,
                         e.real_sample_response is not None,
                         e.make_drain_response, e.sample_ack)
        require(sum(sample_events) <= 1, "sample response retains a registered boundary")

        if e.offer_ar:
            require(self.dma_may_issue and not e.abort, "cannot offer new AR after stop")
            n.ar_offered = True
        if e.accepted_ar:
            require(p.ar_offered and not p.read_owned, "no offered AR to accept")
            n.ar_offered = False
            n.read_owned = True

        if e.r_beat is not None:
            require(p.read_owned, "R requires an accepted AR owner")
            require(p.pcm_offered is None, "held PCM lane must drain before another R")
            r = e.r_beat
            require(isinstance(r, ReadBeat), "invalid R beat")
            require(type(r.rid) is int and r.rid in (0, 1), "invalid RID")
            require(type(r.resp) is int and 0 <= r.resp <= 3, "invalid RRESP")
            require(type(r.address) is int and 0 <= r.address < (1 << 64), "invalid R address")
            if p.poisoned:
                if r.rid == 0 and r.last:
                    n.read_owned = False
                    n.poisoned = False
            else:
                fault = r.fault()
                if fault is not None:
                    n.dma_fault = fault
                    self._publish(n, fault)
                    n.poisoned = not (r.rid == 0 and r.last)
                if r.rid == 0 and r.last:
                    n.read_owned = False

        if e.pcm_offer is not None:
            require(p.pcm_offered is None and not p.dma_verified and
                    not p.host_cancel and p.dma_fault is None and p.result is None,
                    "cannot offer a new PCM lane after stop or over an existing lane")
            lane = e.pcm_offer
            require(isinstance(lane, PcmLane) and
                    type(lane.address) is int and 0 <= lane.address < 16000 and
                    type(lane.data) is int and 0 <= lane.data < (1 << 16),
                    "invalid PCM lane")
            n.pcm_offered = lane
        if e.pcm_accept:
            require(p.pcm_offered is not None, "no offered PCM lane to accept")
            # Cancellation must permit an existing offer to finish, including
            # discard acceptance when its destination ring would be full.
            n.pcm_offered = None

        # Classify ABORT using the pre-event frontier. In particular, the
        # final lane plus ABORT cannot expose a speculative core failure.
        if e.abort and p.result is None:
            n.host_cancel = True
            if not p.dma_verified:
                n.pre_frontier_cancel = True
                n.tentative_core = None

        if e.service_fault and p.result is None:
            n.service_fault = True
            # This diagnostic can precede core START. It is not a synthetic
            # core terminal and cannot certify cleanup of any offered owner.
            if not n.pre_frontier_cancel and n.dma_fault is None:
                n.tentative_core = Result(Status.ERROR, 0x30)

        if e.core_offer:
            require(not p.core_offered and not p.core_started and
                    not p.host_cancel and not e.abort and p.dma_fault is None and
                    not p.service_fault and not e.service_fault and
                    p.result is None, "cannot offer a new core command after stop")
            n.core_offered = True
        if e.core_start:
            require(p.core_offered and not p.core_started and not p.core_owned,
                    "no offered core command to accept")
            # Like AR, an already displayed core command survives ABORT and
            # DMA failure. Once accepted, sustained core_abort drains it.
            n.core_offered = False
            n.core_started = True
            n.core_owned = True

        if e.sample_offer is not None:
            require(p.core_owned and not p.core_terminal_seen, "sample requires running core")
            require(p.offered_sample is None and p.held_sample is None,
                    "sample service is single outstanding")
            # A previously displayed operator command can still handshake in
            # IDLE while canceled and then enter ISSUE_SAMPLE. That drain
            # request must not be mistaken for new uncanceled arithmetic.
            require(type(e.sample_offer) is int and 0 <= e.sample_offer < (1 << 32),
                    "invalid sample tag")
            n.offered_sample = e.sample_offer
        if e.real_sample_response is not None:
            require(p.offered_sample is not None and p.held_sample is None,
                    "real response requires an offered sample")
            r = e.real_sample_response
            require(isinstance(r, SampleResponse) and not r.drain,
                    "caller cannot label a real response as dummy")
            n.offered_sample = None
            n.held_sample = r
        if e.make_drain_response:
            require(self.core_abort, "dummy requires already visible source-close/core-abort")
            require(p.offered_sample is not None and p.held_sample is None,
                    "dummy cannot replace a real held response")
            n.held_sample = SampleResponse(p.offered_sample, 0, 0, False, True)
            n.offered_sample = None
        if e.sample_ack:
            require(p.held_sample is not None, "no held sample response to ACK")
            if p.held_sample.drain:
                require(self.core_abort, "dummy consumption requires visible core-abort")
            n.held_sample = None

        if e.core_result is not None:
            require(p.core_owned and not p.core_terminal_seen, "no new core terminal expected")
            require(p.offered_sample is None and p.held_sample is None,
                    "core terminal cannot bypass sample ownership")
            r = e.core_result
            require(isinstance(r, CoreResult) and r.status in tuple(Status),
                    "invalid core terminal")
            checked = r.checked(p.epoch)
            n.core_terminal_seen = True
            # A closed-source cleanup terminal is not a new architectural
            # error. Before the frontier, host cancellation discards all
            # speculative terminal status, including a coincident result.
            if not n.pre_frontier_cancel and n.dma_fault is None:
                n.tentative_core = Result(Status.ERROR, 0x30) if n.service_fault else checked

        if e.core_drained:
            require(p.core_owned, "core already drained or never started")
            require(p.offered_sample is None and p.held_sample is None,
                    "core drain certificate cannot bypass a pending sample")
            require(n.core_terminal_seen,
                    "core cleanup requires terminal observation even after source close")
            n.core_owned = False

        if e.last_pcm_lane:
            require(e.pcm_accept and p.pcm_offered is not None and
                    p.pcm_offered.address == 15999,
                    "final PCM certificate accompanies acceptance of offered lane 15999")
            require(not p.dma_verified, "final PCM certificate supplied twice")
            require(not p.read_owned and not p.ar_offered and not p.poisoned,
                    "final PCM certificate requires closed read ownership")
            require(p.dma_fault is None, "failed DMA cannot be certified successful")
            if not n.host_cancel and n.dma_fault is None:
                n.dma_verified = True

        # Use the pre-event verified flag, never the flag just established by
        # last_pcm_lane. This is the explicit speculative commit frontier.
        if (n.result is None and p.dma_verified and n.tentative_core is not None
                and not n.core_offered and not n.core_owned):
            if n.tentative_core.status == Status.ERROR:
                self._publish(n, n.tentative_core)
            elif n.tentative_core.status == Status.ABORTED:
                self._publish(n, Result(Status.ABORTED))

        all_drained = (not n.ar_offered and not n.read_owned and
                       n.pcm_offered is None and
                       not n.core_offered and not n.core_owned and
                       n.offered_sample is None and n.held_sample is None)
        if n.result is None and n.host_cancel and all_drained:
            self._publish(n, Result(Status.ABORTED))
        if e.report_ack:
            require(p.result is not None and not p.result_acked, "no existing result to ACK")
            n.result_acked = True
        if n.result_acked and all_drained:
            n.active = False

    def _check(self, s):
        require = self._require
        require(not (s.ar_offered and s.read_owned), "multiple AXI read ownership")
        require(not (s.core_offered and s.core_owned), "multiple core command ownership")
        require(not s.poisoned or (s.read_owned and s.dma_fault is not None),
                "poison requires fault and live read ownership")
        require(not s.dma_verified or
                (not s.ar_offered and not s.read_owned and
                 s.pcm_offered is None and s.dma_fault is None),
                "DMA frontier cannot coexist with failed/open reads")
        require(s.reports in (0, 1), "result must be published at most once per job")
        require((s.result is None) == (s.reports == 0), "result/report accounting mismatch")
        require(not s.result_acked or s.result is not None, "ACK without result")
        require(not (s.offered_sample is not None and s.held_sample is not None),
                "multiple sample ownership")
        require(s.core_owned or (s.offered_sample is None and s.held_sample is None),
                "sample outlives core ownership")
        require(not s.core_terminal_seen or
                (s.offered_sample is None and s.held_sample is None),
                "observed core terminal cannot retain sample ownership")
        require(not s.pre_frontier_cancel or s.tentative_core is None,
                "pre-frontier ABORT must discard tentative terminal")
        if not s.active:
            require(not s.ar_offered and not s.read_owned and
                    s.pcm_offered is None and
                    not s.core_offered and not s.core_owned and
                    s.offered_sample is None and s.held_sample is None,
                    "IDLE cannot retain ownership")
