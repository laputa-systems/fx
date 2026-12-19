const provider_set = @import("../core/gateway/provider_set.zig");
const configured_provider = @import("../core/config/configured_provider.zig");
const chat_completions = @import("../gateway/chat_completions.zig");
const gateway = @import("gateway.zig");

fn configuredBundle(_: ?*anyopaque, definition: *const configured_provider.Definition) provider_set.Bundle {
    return chat_completions.bundle(definition);
}

pub const native = provider_set.Set{
    .gateway = gateway.provider_bundle,
    .configured_fn = configuredBundle,
};
