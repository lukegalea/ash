# Kairo Care Patches

## Tracer Propagation in Context (v3.5.12)

- **File**: `lib/ash/context.ex`
- **Purpose**: Ensure AppSignal tracer propagates through relationship loading
- **Changes**: Added `add_tracer_from_private/2` helper to extract tracer from the query's private context and pipe it into options built from `Ash.Context.to_opts/2`
- **Reason**: Without this, nested relationship queries lose tracing context, which breaks AppSignal monitoring and custom telemetry spans.
