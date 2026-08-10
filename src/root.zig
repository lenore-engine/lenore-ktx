// Turning decoded pixels into the compressed form a GPU samples, and the
// container that carries it.
//
// It produces bytes and nothing else: no device, no filesystem, no sibling
// module. When the conversion runs and where its output lives are decisions
// this has no part in, which is what keeps it usable from a cook step, a tool
// or a test alike.

const bc7 = @import("bc7.zig");
const container = @import("container.zig");
const convert_module = @import("convert.zig");
const mips = @import("mips.zig");

pub const Bc7Error = bc7.Error;
pub const Weighting = bc7.Weighting;
pub const block_size = bc7.block_size;
pub const blocksWide = bc7.blocksWide;
pub const blocksHigh = bc7.blocksHigh;
pub const encodedSize = bc7.encodedSize;
pub const encode = bc7.encode;
pub const encodeRows = bc7.encodeRows;

pub const ContainerError = container.Error;
pub const Semantic = container.Semantic;
pub const identifier = container.identifier;
pub const max_levels = container.max_levels;
pub const levelCount = container.levelCount;
pub const levelExtent = container.levelExtent;
pub const writeContainer = container.write;

pub const MipError = mips.Error;
pub const buildMips = mips.build;
pub const freeMips = mips.free;
pub const halve = mips.halve;

pub const ConvertError = convert_module.Error;
pub const ConvertOptions = convert_module.Options;
pub const automaticWorkers = convert_module.automaticWorkers;
pub const convert = convert_module.convert;
