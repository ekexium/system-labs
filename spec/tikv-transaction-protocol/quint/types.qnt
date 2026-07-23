module types {
  type Timestamp = { physical: int, logical: int }

  type MaybeValue =
    | MissingValue
    | PresentValue(int)

  type MutationOp =
    | NoMutationOp
    | PutMutationOp
    | DeleteMutationOp
    | LockMutationOp
    | InsertMutationOp
    | CheckNotExistsMutationOp

  type AssertionKind =
    | NoAssertion
    | AssertExists
    | AssertNotExists

  type ConstraintMode =
    | NoConstraint
    | ImmediateConstraint
    | DeferredConstraint

  type PessimisticAction =
    | SkipPessimisticCheck
    | DoPessimisticCheck
    | DoConstraintCheck

  type MutationSpec = {
    operation: MutationOp,
    value: MaybeValue,
    assertion: AssertionKind,
    constraint: ConstraintMode,
    pessimisticAction: PessimisticAction,
    shared: bool
  }

  type LockKind =
    | PessimisticLockKind
    | PrewriteLockKind

  type LockMode =
    | ExclusiveLockMode
    | SharedLockMode

  type LockRecord = {
    active: bool,
    key: int,
    txn: int,
    primary: int,
    startTS: Timestamp,
    ttl: int,
    kind: LockKind,
    mode: LockMode,
    mutation: MutationSpec,
    forUpdateTS: Timestamp,
    minCommitTS: Timestamp,
    maxCommitTS: Timestamp,
    useAsyncCommit: bool,
    secondaries: Set[int],
    generation: int,
    txnSize: int,
    lockedWithConflict: bool,
    rollbackTS: Set[Timestamp]
  }

  type KeyLocks = {
    holders: Set[int],
    records: int -> LockRecord,
    waitQueue: List[int]
  }

  type WriteKind =
    | PutWriteKind
    | DeleteWriteKind
    | LockWriteKind
    | RollbackWriteKind

  type WriteRecord = {
    key: int,
    startTS: Timestamp,
    commitTS: Timestamp,
    kind: WriteKind,
    value: MaybeValue,
    rollbackProtected: bool,
    hasOverlappedRollback: bool
  }
  type CommittedStatusCacheEntry = {
    startTS: Timestamp,
    commitTS: Timestamp
  }


  type VisibleVersion = {
    found: bool,
    commitTS: Timestamp,
    value: MaybeValue
  }

  type Engine = {
    locks: int -> KeyLocks,
    writes: Set[WriteRecord],
    committedStatusCache: Set[CommittedStatusCacheEntry]
  }

  type CommitMode =
    | NormalCommitMode
    | OnePhaseCommitMode
    | AsyncCommitMode

  type RequestedMode =
    | RequestNormalCommit
    | RequestOnePhaseCommit
    | RequestAsyncCommit
    | RequestOnePhaseOrAsyncCommit

  type FallbackReason =
    | NoFallback
    | RegionFallback
    | SizeFallback
    | ConstraintFallback
    | CommitTsFallback
    | ProtocolFallback

  type Decision =
    | UndecidedDecision
    | CommittedDecision(Timestamp)
    | RolledBackDecision

  type ClientPhase =
    | IdleClient
    | ActiveClient
    | LockingClient
    | ReadingClient
    | RollingBackPessimisticClient
    | PrewritingClient
    | FlushingClient
    | CommittingPrimaryClient
    | CommittingSecondariesClient
    | CleaningClient
    | ResolvingClient
    | CommittedClient
    | AbortedClient

  type ClientTxn = {
    phase: ClientPhase,
    startTS: Timestamp,
    primaryEstablished: bool,
    primary: int,
    mutations: int -> MutationSpec,
    readTS: Timestamp,
    lastRead: MaybeValue,
    lastReadKey: int,
    readTargetKeys: Set[int],
    lastReadValues: int -> MaybeValue,
    lastReadShape: ReadShape,
    lastReadCommitTS: Timestamp,
    resolvedLocks: Set[int],
    mode: CommitMode,
    requestedMode: RequestedMode,
    fallback: FallbackReason,
    commitTS: Timestamp,
    forUpdateTS: Timestamp,
    maxLockedWithConflictTS: Timestamp,
    forUpdateTSChecks: int -> Timestamp,
    ttl: int,
    minCommitTS: Timestamp,
    maxCommitTS: Timestamp,
    prewritten: Set[int],
    prewriteSent: Set[int],
    committed: Set[int],
    cleaned: Set[int],
    pessimisticLocked: Set[int],
    lockingKeys: Set[int],
    lockingEstablishedPrimary: bool,
    lockingPreviousMutations: int -> MutationSpec,
    lockingShared: bool,
    lockingWaitTimeout: int,
    lockingReturnValues: bool,
    lockingTimedOut: bool,
    lockingCheckExistence: bool,
    lockingOnlyIfExists: bool,
    lockingValues: int -> MaybeValue,
    lockingExisting: Set[int],
    dirtyKeys: Set[int],
    flushingKeys: Set[int],
    pipelinedKeys: Set[int],
    flushed: Set[int],
    flushGeneration: int,
    commitAfterFlush: bool,
    mustRollback: bool,
    pendingRegions: Set[int],
    completedRegions: Set[int],
    recoveryTargetTxn: int,
    recoveryCheckedRegions: Set[int],
    recoveryResolvedRegions: Set[int],
    recoveryPrimaryChecked: bool,
    recoveryPrimaryRolledBack: bool,
    recoveryPrimaryCommitTS: Timestamp,
    recoveryLockedKey: int,
    recoveryForceSyncCommit: bool,
    recoveryPessimisticRollback: bool,
    recoveryAsyncCommitAllowed: bool,
    recoveryMinCommitTS: Timestamp,
    recoveryCommitTS: Timestamp,
    recoveryInconsistent: bool,
    recoverySawRollback: bool,
    recoveryPrimary: int,
    recoveryStartTS: Timestamp,
    recoverySecondaries: Set[int],
    recoveryLockKind: LockKind,
    recoveryForUpdateTS: Timestamp,
    recoveryLockTxnSize: int,
    recoveryLockedWithConflict: bool,
    pendingAttempts: Set[int],
    retries: int,
    commitRetries: int,
    crashed: bool,
    undetermined: bool,
    pessimistic: bool,
    commitReturned: bool,
    large: bool,
    pipelined: bool,
    aggressiveLocking: bool,
    fairLocking: bool,
    sharedLocking: bool,
    hasSharedLocks: bool,
    heartbeatCount: int,
    heartbeatFailures: int,
    maxLifetime: int
  }

  type ReadShape =
    | PointReadShape
    | BatchReadShape
    | ForwardScanShape
    | ReverseScanShape

  type RpcKind =
    | SnapshotReadRpc
    | PrewriteRpc
    | FlushRpc
    | CommitRpc
    | CleanupRpc
    | PessimisticLockRpc
    | PessimisticRollbackRpc
    | CheckTxnStatusRpc
    | CheckSecondaryLocksRpc
    | ResolveLockRpc
    | ResolveLockLiteRpc
    | ResolvePessimisticRpc
    | HeartbeatRpc

  type RpcOutcome =
    | OutcomeOk
    | OutcomeLocked
    | OutcomeWriteConflict
    | OutcomeAssertionFailed
    | OutcomeConstraintFailed
    | OutcomeAlreadyRolledBack
    | OutcomeTxnNotFound
    | OutcomePessimisticLockNotFound
    | OutcomeAlreadyCommitted
    | OutcomeCommitTsTooLarge
    | OutcomeTtlAlive
    | OutcomeTtlExpired
    | OutcomeCommitTsExpired
    | OutcomeDeadlock
    | OutcomeWait
    | OutcomeTimeout
    | OutcomeOnePcCommitted
    | OutcomeAsyncPrewritten
    | OutcomePessimisticRolledBack
    | OutcomeNonAsyncCommitLock
    | OutcomePrimaryMismatch
    | OutcomeRejected

  type TxnStatusKind =
    | StatusUncertain
    | StatusLocked
    | StatusCommitted
    | StatusRolledBack

  type RpcRequest = {
    kind: RpcKind,
    txn: int,
    callerTxn: int,
    region: int,
    keys: Set[int],
    mutations: int -> MutationSpec,
    primary: int,
    startTS: Timestamp,
    commitTS: Timestamp,
    forUpdateTS: Timestamp,
    expectedForUpdateTS: int -> Timestamp,
    readTS: Timestamp,
    currentTS: Timestamp,
    callerStartTS: Timestamp,
    ttl: int,
    minCommitTS: Timestamp,
    maxCommitTS: Timestamp,
    useAsyncCommit: bool,
    tryOnePc: bool,
    forceSyncCommit: bool,
    rollbackIfNotExist: bool,
    verifyIsPrimary: bool,
    protectRollback: bool,
    isRetryRequest: bool,
    isLite: bool,
    isPessimistic: bool,
    returnValues: bool,
    checkExistence: bool,
    onlyIfExists: bool,
    allowLockWithConflict: bool,
    lockMode: LockMode,
    waitTimeout: int,
    fairLocking: bool,
    generation: int,
    txnSize: int,
    readShape: ReadShape,
    resolvedLocks: Set[int]
  }

  type RpcResponse = {
    request: RpcRequest,
    outcome: RpcOutcome,
    lockTxn: int,
    lockKey: int,
    readValue: MaybeValue,
    values: int -> MaybeValue,
    existing: Set[int],
    commitTS: Timestamp,
    lockedWithConflictTS: int -> Timestamp,
    minCommitTS: Timestamp,
    lockUseAsyncCommit: bool,
    lockPrimary: int,
    lockStartTS: Timestamp,
    lockSecondaries: Set[int],
    lockKind: LockKind,
    lockForUpdateTS: Timestamp,
    lockTxnSize: int,
    lockLockedWithConflict: bool,
    ttl: int,
    status: TxnStatusKind,
    released: Set[int]
  }

  type MessageDirection =
    | RequestDirection
    | ResponseDirection

  type Envelope = {
    messageId: int,
    attemptId: int,
    copyIndex: int,
    automaticCopy: bool,
    direction: MessageDirection,
    request: RpcRequest,
    response: RpcResponse
  }

  type WaitRecord = {
    waiter: int,
    holder: int,
    key: int,
    deadline: int,
    fair: bool
  }

  type ResolutionKind =
    | OrdinaryResolution
    | LiteResolution
    | PessimisticResolution
    | AsyncResolution

  type ResolutionRecord = {
    resolver: int,
    targetTxn: int,
    key: int,
    kind: ResolutionKind,
    decision: Decision
  }

  type WorkKind =
    | BeginWork
    | ReadWork
    | WriteWork
    | LockWork
    | CommitWork
    | RollbackWork

  type WorkItem = {
    kind: WorkKind,
    key: int,
    mutation: MutationSpec,
    readShape: ReadShape,
    requestedMode: RequestedMode,
    pessimistic: bool,
    large: bool,
    pipelined: bool,
    aggressiveLocking: bool,
    fairLocking: bool,
    sharedLocking: bool,
    waitTimeout: int,
    returnValues: bool,
    checkExistence: bool,
    onlyIfExists: bool
  }

  type HistoryKind =
    | BeginEvent
    | ReadInvokeEvent
    | ReadReturnEvent
    | WriteEvent
    | LockEvent
    | CommitInvokeEvent
    | CommitReturnEvent
    | AbortReturnEvent
    | RpcSendEvent
    | RpcExecuteEvent
    | RpcHandleEvent
    | ResolveEvent
    | CrashEvent

  type HistoryEvent = {
    kind: HistoryKind,
    txn: int,
    key: int,
    value: MaybeValue,
    startTS: Timestamp,
    commitTS: Timestamp,
    rpcKind: RpcKind,
    outcome: RpcOutcome,
    attemptId: int,
    automaticCopy: bool
  }

  type Config = {
    txns: Set[int],
    keys: Set[int],
    regions: Set[int],
    attempts: Set[int],
    messages: Set[int],
    values: Set[int],
    keyRegions: int -> int,
    defaultTxn: int,
    defaultKey: int,
    defaultRegion: int,
    defaultAttempt: int,
    defaultMessage: int,
    defaultValue: int,
    maxPhysicalTime: int,
    maxLogicalTime: int,
    maxTTL: int,
    asyncSafeWindow: int,
    maxHeartbeatFailures: int,
    maxRetries: int,
    maxAutomaticCopies: int,
    maxFlushGeneration: int,
    maxHistory: int,
    enableLoss: bool,
    enableDuplication: bool,
    enableCrash: bool,
    enableOnePhaseCommit: bool,
    enableAsyncCommit: bool,
    enablePessimistic: bool,
    enablePipelined: bool,
    enableAdvancedLocking: bool,
    enableLargeTransactions: bool
  }

  type ProtocolState = {
    physicalTime: int,
    lastTS: Timestamp,
    engine: Engine,
    clients: int -> ClientTxn,
    decisions: int -> Decision,
    network: Set[Envelope],
    serverInbox: Set[Envelope],
    clientInbox: Set[Envelope],
    attemptRequests: int -> RpcRequest,
    attemptRetryCounts: int -> int,
    operationRetryRequests: int -> RpcRequest,
    operationRetriesPending: Set[int],
    usedAttempts: Set[int],
    acceptedAttempts: Set[int],
    waits: Set[WaitRecord],
    resolutions: Set[ResolutionRecord],
    history: List[HistoryEvent],
    workloads: int -> List[WorkItem],
    workloadCursor: int -> int
  }

  type ServerResult = {
    engine: Engine,
    lastTS: Timestamp,
    decisions: int -> Decision,
    waits: Set[WaitRecord],
    response: RpcResponse,
    resolutions: Set[ResolutionRecord]
  }
}
