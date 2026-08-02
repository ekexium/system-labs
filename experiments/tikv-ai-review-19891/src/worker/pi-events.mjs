export function compactPiEvent(event) {
  if (event?.type !== 'message_update') return event;
  const { message: _cumulativeMessage, ...withoutMessage } = event;
  const update = event.assistantMessageEvent;
  if (update === null || typeof update !== 'object' || Array.isArray(update)) return withoutMessage;
  const { partial: _cumulativePartial, ...withoutPartial } = update;
  return { ...withoutMessage, assistantMessageEvent: withoutPartial };
}
