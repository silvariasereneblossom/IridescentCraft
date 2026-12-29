// Mekanism's cables, pipes, tubes, transporters and conductors have no collision: players and mobs walk through them.
// They keep their outline, so they can still be targeted, configured and broken.
//
// SRG names of BlockBehaviour in 1.20.1 (read from mcp_config's mappings, not from memory):
//   m_5939_ = getCollisionShape   what entities bump into   <- the one patched here
//   m_5940_ = getShape            the outline the crosshair hits. 1.0.0 and 1.0.1 patched this one by mistake: the
//                                 cables stayed solid and could not be clicked.
// The jar has to be on the client AND the server: a server that still collides pushes the player back.
var ASMAPI = Java.type('net.minecraftforge.coremod.api.ASMAPI');
var Opcodes = Java.type('org.objectweb.asm.Opcodes');
var InsnNode = Java.type('org.objectweb.asm.tree.InsnNode');
var MethodInsnNode = Java.type('org.objectweb.asm.tree.MethodInsnNode');

function initializeCoreMod() {
    return {
        'mek_walkable_transmitters': {
            'target': {
                'type': 'CLASS',
                'name': 'mekanism.common.block.transmitter.BlockTransmitter'
            },
            'transformer': function(classNode) {
                var collision = ASMAPI.mapMethod('m_5939_');
                var methods = classNode.methods;

                for (var i = 0; i < methods.size(); i++) {
                    var method = methods.get(i);
                    if (method.name === collision) {
                        // return Shapes.empty();
                        method.instructions.clear();
                        method.localVariables = null;
                        method.tryCatchBlocks.clear();
                        method.maxStack = 1;
                        method.maxLocals = 5;
                        method.instructions.add(new MethodInsnNode(
                            Opcodes.INVOKESTATIC,
                            'net/minecraft/world/phys/shapes/Shapes',
                            ASMAPI.mapMethod('m_83040_'),
                            '()Lnet/minecraft/world/phys/shapes/VoxelShape;',
                            false
                        ));
                        method.instructions.add(new InsnNode(Opcodes.ARETURN));

                        ASMAPI.log('INFO', '[WalkableCables] Patched BlockTransmitter.' + method.name + ' (getCollisionShape)');
                        return classNode;
                    }
                }
                ASMAPI.log('WARN', '[WalkableCables] getCollisionShape not found: Mekanism cables are solid');
                return classNode;
            }
        }
    };
}
