//---------------------------------------------------------------------------
// lockstep.h : lock-step comparison of mmRISC-3 with Spike, at commit
// (Doc/UARCH.md section 7)
//
// The DUT reports every committed instruction as a Commit record, in program
// order (a fused pair as its 2 instructions). For each record the reference,
// Spike's processor_t on a memory of its own loaded from the same ELF file,
// steps one instruction and the two are compared:
//   pc, the instruction, whether it trapped (and the cause), the register it
//   wrote (integer or FP) and the value, the store it made (address, data,
//   size).
// Rules the DUT and its test bench keep so that the two streams can agree:
//   - HTIF: the reference answers a store to tohost at once (tohost back to
//     0 before its next instruction); exit is tohost = code << 1 | 1, a
//     character is device 1, command 1 (Plan/icount/port/minilib.c). The
//     DUT's test bench answers it when the store reaches its memory.
//   - Reads of the counters that differ by nature (cycle, time, mcycle, the
//     HPM counters and their OF bits in scountovf), of the HPM events (the implementation's), of the
//     triggers (tselect, tdata1-3, tinfo: the core's are mcontrol only) and of the
//     implementation's identity (mvendorid, marchid, mimpid) take the DUT's
//     value: the reference's register is set to it after the step.
//   - Where the core's CSRs make other legal choices than Spike's
//     (LockstepCfg: misa read-only, mcountinhibit, medeleg's bit 18, the
//     reserved modes of mtvec / stvec, stimecmp's value after reset), the reference is put where the core
//     is after each CSR instruction; mcountinhibit is kept here (Spike has
//     none), and while its IR bit is set each instruction's count is taken
//     back from minstret (the writing instruction counts under the old bit).
//   - So do loads of tohost and fromhost (SIM/CORE): in the core a store to
//     tohost goes through the store queue and the D$ before the test bench
//     sees it and puts tohost back to 0, so a loop polling tohost runs more
//     times than in the reference; with the core's value the reference runs
//     the same loop.
//   - CBO.ZERO is a store of 64 zero bytes at its block (st_size 64): Spike's
//     64 byte stores are folded into it, the DUT's record gives the block. Its
//     fault's tval is the address given (rs1), not Spike's block base.
//   - The first half of a fused pair whose result is not written (one write
//     per pair, OOO_FUSE W1) sets rd_skip: only its pc and instruction are
//     compared.
// Interrupts are traps with bit 63 of the cause (the DUT's tr_int). Since
// step 1.8 I1 (Plan/OOC.md 29.78) the reference takes the interrupt the DUT
// took, at that record: Spike's mip is set to that one bit for the step (and
// put back after it); at every other step its pending interrupts are hidden
// (mip at SSIP alone for the step, or mie at 0 for a CSR instruction on mip /
// sip), so it never takes one from a device the DUT did not. SSIP is set and
// cleared by CSR writes alone, the same in both, so the reference takes it
// where it would and a DUT taking it later fails. Reads of mip / sip take the DUT's value. A
// WFI retires and the reference goes on (the DUT's ends when an interrupt is
// pending). The devices (LockstepCfg::dev: the CLINT, the PLIC, the bench's
// interrupt sources) answer the reference's loads with the DUT's value and
// take its stores; outside them and the RAM an access faults, as before.
//---------------------------------------------------------------------------
#pragma once
#include <cstdint>
#include <memory>
#include <string>
#include <utility>
#include <vector>

struct Commit {
    uint64_t pc = 0;
    uint32_t insn = 0;         // the instruction bits (a compressed one in the low 16)
    bool     trap = false;     // did not retire: an exception at pc (cause below)
    uint64_t cause = 0;
    int      rd = -1;          // the register written, -1: none (x0 counts as none)
    bool     rd_fp = false;    // rd is an FP register
    uint64_t rd_val = 0;
    bool     rd_skip = false;  // first half of a fused pair, result not written
    bool     st = false;       // a store
    uint64_t st_addr = 0;
    uint64_t st_data = 0;      // the bytes stored, in the low st_size bytes
    int      st_size = 0;
    uint64_t st_pa = 0;        // the reference's: the store's physical address (Sv39, step 1.8 V1; not compared)
};

struct LockstepCfg {
    std::string elf;
    // the instruction set of mmRISC-2 Rev.02, which mmRISC-3 keeps
    std::string isa = "rv64imafdc_zicboz_zicntr_zicond_zicsr_zifencei_zihintntl_zihintpause_zihpm"
                      "_zba_zbb_zbc_zbs_smcntrpmf_sscofpmf_sstc";
    std::string priv = "MSU";
    uint64_t    mem_base = 0x80000000ull;
    uint64_t    mem_size = 64ull << 20;
    unsigned    pmp_regions = 8;      // mmRISC-2's 8 entries (step 1.8 P1: 16 had Spike keep entries 8 to 15, which
                                      //  the core reads 0 and does not check)
    uint64_t    pmp_grain = 4096;     // mmRISC-4: a page (P1 S3.3)
    // the CSRs where the core (mmRISC-2's CORE_CSR) and Spike make different
    // legal choices: the reference is put where the core is (0 / false: Spike's own)
    uint64_t    misa = 0x800000000014112Full;  // read-only, this value (Spike: writable)
    uint64_t    mcountinhibit = 0x1d;          // its bits (CY, IR, HPM3-4; Spike has none):
                                               //  kept here, IR stops minstret
    uint64_t    medeleg_zero = 1ull << 18;     // read 0 (software check: no Zicfilp / Zicfiss)
    // the devices on the DUT's peripheral bus (base, size): a load takes the DUT's value
    std::vector<std::pair<uint64_t, uint64_t>> dev = {
        {0x02000000ull, 0x10000ull},        // the CLINT (OOO_CPU's CPU_MMIO)
        {0x0c000000ull, 0x400000ull},       // the PLIC
        {0x11000000ull, 0x1000ull}};        // the bench's device (tb_core's Uc)
    uint64_t    stimecmp_reset = ~0ull;        // stimecmp after reset (the core's; Spike: 0)
    bool        tvec_mode0 = true;             // mtvec / stvec: a reserved mode is written as
                                               //  direct (Spike: bit 1 cleared)
};

class Lockstep {
public:
    explicit Lockstep(const LockstepCfg& cfg);
    ~Lockstep();
    // compare one committed instruction of the DUT; false and a reason on a
    // mismatch (the reference has stepped past it either way)
    bool check(const Commit& dut, std::string* why);
    // the reference's own next commit (what a correct DUT reports): for the
    // self-test, and for running the reference alone
    Commit step_ref();
    bool exited() const;        // HTIF exit seen
    int  exit_code() const;
    uint64_t steps() const;     // instructions the reference has stepped
    const std::string& output() const;   // characters printed through HTIF
    bool     last_dev_load() const;      // the last instruction checked loaded from a device (its value the DUT's)
    uint64_t last_dev_pa() const;        // ... that load's physical address (P1 S3.3)
    uint64_t last_st_pa() const;         // the physical address of the last store checked (its virtual one translated
                                         //  by the reference's tables: the bench's architectural memory, step 1.8 V1)
    // debug (step 1.8 J1): the reference's state where the DUT is halted (its next instruction not stepped), for a
    // debugger's reads to be checked against and its writes to be put into it as well
    uint64_t pc() const;                 // the next pc (a pending record's: below)
    bool     pending() const;            // the next record is kept from the last step (a trigger's breakpoint: Spike
                                         //  ran the handler's first instruction already; its state is past it)
    void     set_pc(uint64_t v);
    uint64_t x(int n) const;             // x0 .. x31
    void     set_x(int n, uint64_t v);
    uint64_t f(int n) const;             // f0 .. f31 (the low 64 bits)
    void     set_f(int n, uint64_t v);   // (NaN-boxed; mstatus.FS made dirty, as the core does)
    bool     peek(uint64_t pa, int size, uint64_t* v) const;    // the memory (RAM only), size 1, 2, 4, 8
    bool     poke(uint64_t pa, int size, uint64_t v);
    bool     csr(unsigned addr, uint64_t* v) const;             // a CSR's value (false: Spike has none)
    void     set_csr(unsigned addr, uint64_t v);
    bool     fs_on() const;              // mstatus.FS not Off
    const std::vector<std::pair<uint64_t, uint8_t>>& last_vst() const;   // the bytes a vector store just checked wrote (physical addresses; P2 V2)
    const uint64_t* vreg(int r) const;   // a vector register's 4 words (VLEN 256; mmRISC-4 P2 V1.3)
    uint32_t next_insn();                // the instruction at pc (a compressed one in the low 16)
    void     step_no_irq(bool on);       // the DUT is stepped by its debugger: no interrupt (dcsr.stepie 0), SSIP neither
private:
    struct Impl;
    std::unique_ptr<Impl> p;
};
