//---------------------------------------------------------------------------
// lockstep.cc : the reference of the lock-step comparison (lockstep.h)
//
// Spike is used as a library (libriscv of spike-install): a processor_t on a
// simif_t of our own (one RAM region, no devices), stepped one instruction
// at a time, its commit log (log_reg_write / log_mem_write, keyed reg << 4 |
// type: 0 integer, 1 FP, 4 CSR) read after each step. Whether the step
// retired an instruction or took a trap is told by minstret (and, while
// minstretcfg filters it, by a write of mcause or scause).
//---------------------------------------------------------------------------
#include "lockstep.h"

#include <cstdio>
#include <cstring>
#include <fstream>
#include <iostream>
#include <map>
#include <sstream>
#include <stdexcept>
#include <vector>

#include "riscv/cfg.h"
#include "riscv/encoding.h"
#include "riscv/isa_parser.h"
#include "riscv/mmu.h"
#include "riscv/processor.h"
#include "riscv/simif.h"

namespace {

// ---- a minimal ELF64 loader: PT_LOAD segments, and the symbols tohost and
// fromhost
struct Elf {
    uint64_t entry = 0, tohost = 0, fromhost = 0;
    std::vector<std::pair<uint64_t, std::vector<uint8_t>>> segs;   // paddr, bytes (memsz)
};

template <class T> T rd_le(const std::vector<uint8_t>& f, size_t o)
{
    if (o + sizeof(T) > f.size()) throw std::runtime_error("ELF: truncated");
    T v; std::memcpy(&v, &f[o], sizeof(T)); return v;
}

Elf load_elf(const std::string& path)
{
    std::ifstream in(path, std::ios::binary);
    if (!in) throw std::runtime_error("cannot open " + path);
    std::vector<uint8_t> f((std::istreambuf_iterator<char>(in)), std::istreambuf_iterator<char>());
    if (f.size() < 64 || std::memcmp(f.data(), "\177ELF", 4) || f[4] != 2)
        throw std::runtime_error(path + ": not an ELF64 file");
    Elf e;
    e.entry = rd_le<uint64_t>(f, 24);
    uint64_t phoff = rd_le<uint64_t>(f, 32), shoff = rd_le<uint64_t>(f, 40);
    uint16_t phentsize = rd_le<uint16_t>(f, 54), phnum = rd_le<uint16_t>(f, 56);
    uint16_t shentsize = rd_le<uint16_t>(f, 58), shnum = rd_le<uint16_t>(f, 60);
    for (unsigned i = 0; i < phnum; i++) {
        size_t ph = phoff + (size_t)i * phentsize;
        if (rd_le<uint32_t>(f, ph) != 1) continue;               // PT_LOAD
        uint64_t off = rd_le<uint64_t>(f, ph + 8), paddr = rd_le<uint64_t>(f, ph + 24);
        uint64_t filesz = rd_le<uint64_t>(f, ph + 32), memsz = rd_le<uint64_t>(f, ph + 40);
        if (off + filesz > f.size()) throw std::runtime_error("ELF: segment past the end");
        std::vector<uint8_t> b(memsz, 0);
        std::memcpy(b.data(), &f[off], filesz);
        e.segs.push_back({paddr, std::move(b)});
    }
    // the symbol table: tohost, fromhost
    for (unsigned i = 0; i < shnum; i++) {
        size_t sh = shoff + (size_t)i * shentsize;
        if (rd_le<uint32_t>(f, sh + 4) != 2) continue;           // SHT_SYMTAB
        uint64_t off = rd_le<uint64_t>(f, sh + 24), size = rd_le<uint64_t>(f, sh + 32);
        uint32_t link = rd_le<uint32_t>(f, sh + 40);
        size_t str = shoff + (size_t)link * shentsize;
        uint64_t stroff = rd_le<uint64_t>(f, str + 24);
        for (uint64_t s = off; s + 24 <= off + size; s += 24) {
            uint32_t name = rd_le<uint32_t>(f, s);
            if (stroff + name >= f.size()) continue;
            const char* n = (const char*)&f[stroff + name];
            if (!std::strcmp(n, "tohost")) e.tohost = rd_le<uint64_t>(f, s + 8);
            if (!std::strcmp(n, "fromhost")) e.fromhost = rd_le<uint64_t>(f, s + 8);
        }
    }
    return e;
}

// ---- the memory of the reference: one RAM region, and the devices (LockstepCfg::dev),
// whose loads read 0 (the DUT's value is taken after the step) and whose stores are dropped
class Mem : public simif_t {
public:
    Mem(const LockstepCfg& c, cfg_t* cfg) : base(c.mem_base), ram(c.mem_size, 0), cfg(cfg), dev(c.dev) {}
    char* addr_to_mem(reg_t a) override
    {
        return (a >= base && a - base < ram.size()) ? (char*)&ram[a - base] : nullptr;
    }
    bool is_dev(reg_t a, size_t n) const
    {
        for (auto& d : dev) if (a >= d.first && a + n <= d.first + d.second) return true;
        return false;
    }
    bool mmio_load(reg_t a, size_t n, uint8_t* b) override
    {
        if (no_dev || !is_dev(a, n)) return false;
        std::memset(b, 0, n); dev_load = true; dev_pa = a; return true;
    }
    bool mmio_store(reg_t a, size_t n, const uint8_t*) override { return !no_dev && is_dev(a, n); }
    // (P1 S3.3: no instruction is fetched from a device, and none does an atomic or cbo.zero: access faults)
    bool mmio_fetch(reg_t, size_t, uint8_t*) override { return false; }
    bool no_dev = false;
    bool dev_load = false;
    uint64_t dev_pa = 0;
    void proc_reset(unsigned) override {}
    const cfg_t& get_cfg() const override { return *cfg; }
    const std::map<size_t, processor_t*>& get_harts() const override { return harts; }
    const char* get_symbol(uint64_t) override { return nullptr; }
    uint64_t base;
    std::vector<uint8_t> ram;
    cfg_t* cfg;
    std::map<size_t, processor_t*> harts;
    std::vector<std::pair<uint64_t, uint64_t>> dev;
};

// the counters whose reads differ between a real core and Spike by nature
// the implementation's identity (mvendorid, marchid, mimpid): the DUT's, as the counters
// and the HPM events (what each number counts is the implementation's)
bool impl_csr(unsigned csr)
{
    return csr == CSR_MVENDORID || csr == CSR_MARCHID || csr == CSR_MIMPID ||
           (csr >= CSR_MHPMEVENT3 && csr <= CSR_MHPMEVENT31) ||
           // Sdtrig: the core's 4 triggers are mcontrol (type 2) only, Spike's take types 2 to 6; OpenSBI probes
           // them at its start (tinfo, tdata1's type through tselect), nothing here sets one (step 1.8 L1)
           (csr >= CSR_TSELECT && csr <= CSR_TINFO);
}

// the pending interrupts: the DUT's lines are not the reference's (it takes only the DUT's)
// CBO.ZERO (Zicboz): MISC-MEM, funct3 2, rd 0, the immediate 4
bool cbo_zero(uint32_t insn) { return (insn & 0xfff07fffu) == 0x0040200fu; }

bool irq_csr(unsigned csr) { return csr == CSR_MIP || csr == CSR_SIP; }

bool counter_csr(unsigned csr)
{
    return csr == CSR_CYCLE || csr == CSR_TIME || csr == CSR_MCYCLE ||
           csr == CSR_SCOUNTOVF ||           // (the counters' OF bits: Spike's counters count no events, step 1.8 K1)
           (csr >= CSR_HPMCOUNTER3 && csr <= CSR_HPMCOUNTER31) ||
           (csr >= CSR_MHPMCOUNTER3 && csr <= CSR_MHPMCOUNTER31);
}

std::string hex(uint64_t v)
{
    char b[24]; std::snprintf(b, sizeof b, "%llx", (unsigned long long)v); return b;
}

}  // namespace

struct Lockstep::Impl {
    LockstepCfg c;
    cfg_t cfg;
    std::unique_ptr<isa_parser_t> isa;
    std::unique_ptr<Mem> mem;
    std::unique_ptr<processor_t> proc;
    FILE* devnull = nullptr;
    std::ostringstream sout;
    uint64_t tohost = 0, fromhost = 0, nsteps = 0;
    bool htif_load = false;     // the last step read tohost or fromhost
    bool dev_load = false;      // the last step read a device
    int irq = -1;               // the interrupt the DUT took at this record (its cause), or -1
    bool no_irq = false;        // the DUT is stepped by its debugger: no interrupt at all (step 1.8 J1)
    uint64_t last_pa = 0;       // the last store's physical address
    uint64_t ih = 0;            // mcountinhibit as the core has it (LockstepCfg)
    bool exited = false;
    int code = 0;
    std::string out;

    explicit Impl(const LockstepCfg& lc) : c(lc)
    {
        Elf e = load_elf(c.elf);
        if (!e.tohost) throw std::runtime_error(c.elf + ": no tohost symbol");
        tohost = e.tohost;
        fromhost = e.fromhost ? e.fromhost : e.tohost + 8;
        cfg.isa = c.isa.c_str();
        cfg.priv = c.priv.c_str();
        cfg.misaligned = false;                    // misaligned accesses trap, as in mmRISC-2
        cfg.pmpregions = c.pmp_regions;
        cfg.pmpgranularity = c.pmp_grain;
        cfg.trigger_count = 4;                     // the core's 4 (CORE_CSR TRIGGERS; Sdtrig, step 1.8 J1)
        cfg.mem_layout = {mem_cfg_t(c.mem_base, c.mem_size)};
        cfg.start_pc = e.entry;
        cfg.hartids = {0};
        isa.reset(new isa_parser_t(cfg.isa, cfg.priv));
        mem.reset(new Mem(c, &cfg));
        for (auto& s : e.segs) {
            char* m = mem->addr_to_mem(s.first);
            if (!m || !mem->addr_to_mem(s.first + s.second.size() - 1))
                throw std::runtime_error("ELF segment at 0x" + hex(s.first) + " outside the memory");
            std::memcpy(m, s.second.data(), s.second.size());
        }
        devnull = std::fopen("/dev/null", "w");
        proc.reset(new processor_t(isa.get(), &cfg, mem.get(), 0, false, devnull, sout));
        mem->harts[0] = proc.get();
        proc->get_mmu()->set_cache_blocksz(64);    // CBO.ZERO's block (sim_t sets it from --blocksz; unset, cbo.zero
                                                    //  zeroed at a base of garbage: step 1.8 L1), the core's 64 bytes
        proc->enable_log_commits();                 // fills log_reg_write / log_mem_write
        proc->get_state()->pc = e.entry;
        // stimecmp's reset value is not specified (Sstc): the core's CORE_CSR starts at all ones ("never"), Spike's
        // at 0; OpenSBI reads it when it probes the hart (step 1.8 L1)
        if (c.stimecmp_reset) proc->put_csr(CSR_STIMECMP, c.stimecmp_reset);
    }
    ~Impl() { proc.reset(); if (devnull) std::fclose(devnull); }

    // the instruction at pc, by halves, each at its physical address (Sv39 for fetch since step 1.8 V2: the current
    // privilege, no MPRV); a half that cannot be read is 0 (its fetch faults: the core gives zeros there too)
    uint16_t half(uint64_t va)
    {
        uint64_t pa;
        if (!walk(va, true, pa)) return 0;
        char* m = mem->addr_to_mem(pa);
        if (!m) return 0;
        uint16_t h; std::memcpy(&h, m, 2);
        return h;
    }
    uint32_t fetch(uint64_t pc)
    {
        uint16_t lo = half(pc);
        if ((lo & 3) != 3) return lo;
        return lo | (uint32_t)half(pc + 2) << 16;
    }

    // HTIF on a store to tohost: answered at once. Device 0 command 0 with
    // bit 0 set is the exit (code in the payload above bit 0), device 1
    // command 1 a character; the device must be checked first, since a
    // character's payload can have bit 0 set too
    void htif()
    {
        uint64_t* t = (uint64_t*)mem->addr_to_mem(tohost);
        if (!t || !*t) return;
        uint64_t v = *t;
        unsigned dev = (unsigned)(v >> 56), cmd = (unsigned)(v >> 48) & 0xff;
        if (dev == 0 && cmd == 0 && (v & 1)) { exited = true; code = (int)((v << 16) >> 17); }   // exit
        else if (dev == 1 && cmd == 1) out += (char)(v & 0xff);                                // a character
        *t = 0;
    }

    // a store's physical address: Sv39 by the reference's satp, its effective privilege (MPRV with MPP in M) and
    // its memory (the store went: the walk succeeds), after the step (step 1.8 V1)
    // (a fetch: the current privilege; a load or store: MPRV with MPP in M). False if the walk finds no valid leaf
    bool walk(uint64_t va, bool ifetch, uint64_t& pa)
    {
        state_t* s = proc->get_state();
        reg_t ms = proc->get_csr(CSR_MSTATUS), satp = proc->get_csr(CSR_SATP);
        reg_t eff = (!ifetch && (ms & MSTATUS_MPRV) && s->prv == PRV_M) ? (ms & MSTATUS_MPP) >> 11 : s->prv;
        pa = va;
        if (eff == PRV_M || (satp >> 60) != 8) return true;
        uint64_t table = satp & ((1ull << 44) - 1);
        for (int lvl = 2; lvl >= 0; lvl--) {
            uint64_t* e = (uint64_t*)mem->addr_to_mem((table << 12) | (((va >> (12 + 9 * lvl)) & 511) << 3));
            if (!e) return false;
            uint64_t pte = *e, ppn = (pte >> 10) & ((1ull << 44) - 1);
            if (!(pte & PTE_V)) return false;
            if (pte & (PTE_R | PTE_X)) {
                uint64_t m = (1ull << (12 + 9 * lvl)) - 1;
                pa = ((ppn << 12) & ~m) | (va & m);
                return true;
            }
            table = ppn;
        }
        return false;
    }
    uint64_t pa_of(uint64_t va)
    {
        uint64_t pa;
        walk(va, false, pa);
        return pa;
    }

    // one step of the reference, as a Commit record
    // a trigger's trap (Sdtrig, step 1.8 J1): Spike takes it inside step(1) and goes on to run the handler's first
    // instruction in the same step (the matched_t catch does not end it); that instruction's record is kept here and
    // given as the next commit
    // vector loads and stores (P2 V2): the opcodes of the FP ones with other widths. Of one that traps the core has done
    // nothing, vstart is as it was (the specification allows it; Spike has done the elements before the exception's):
    // the registers, vstart and the memory are put back. Not so of those by elements (P2 V4: velem): the elements before it
    // are done, and vstart is the exception's, in both
    static bool vmem(uint32_t i) { unsigned o = i & 0x7f, w = i >> 12 & 7; return (o == 0x07 || o == 0x27) && (w == 0 || w > 4); }
    static bool velem(uint32_t i) { unsigned m = i >> 26 & 3, u = i >> 20 & 31; return vmem(i) && !(i >> 28 & 1) && (m || (i >> 29 && (!u || (u == 16 && !(i & 0x20))))); }
    std::vector<std::pair<uint64_t, uint8_t>> vst;     // a vector store's bytes
    std::vector<char> v_regs, v_mem;
    reg_t v_start = 0;

    bool pend_v = false, pend_htif = false, pend_dev = false;
    Commit pend;

    Commit step()
    {
        state_t* s = proc->get_state();
        if (pend_v) {
            pend_v = false; htif_load = pend_htif; dev_load = pend_dev; nsteps++;
            htif();
            return pend;
        }
        Commit r;
        r.pc = s->pc;
        r.insn = fetch(r.pc);
        // a CSR instruction: what it writes, from the state before the step
        unsigned opc = r.insn & 0x7f, f3 = (r.insn >> 12) & 7, csr = r.insn >> 20, rs1 = (r.insn >> 15) & 31;
        bool csr_op = opc == 0x73 && f3 != 0 && f3 != 4;
        bool csr_wr = csr_op && ((f3 & 3) == 1 || rs1 != 0);
        uint64_t src = (f3 & 4) ? rs1 : (uint64_t)s->XPR[rs1];
        auto wval = [&](uint64_t old) { return (f3 & 3) == 1 ? src : (f3 & 3) == 2 ? old | src : old & ~src; };
        uint64_t pre = (csr_wr && (csr == CSR_MISA || csr == CSR_MTVEC || csr == CSR_STVEC)) ? proc->get_csr(csr) : 0;
        bool ir_off = (ih & 4) != 0;                       // mcountinhibit.IR
        reg_t inst0 = proc->get_csr(CSR_MINSTRET), ir_cfg0 = proc->get_csr(CSR_MINSTRETCFG);
        // the interrupts (lockstep.h): the DUT's alone, or none; mie hides them for a CSR instruction on mip / sip
        auto mip = s->mip;
        reg_t mip0 = mip->read(), mie0 = 0;
        // (an interrupt is taken before the instruction runs: mip goes back as it was)
        // (the debugger stepping the DUT, no_irq: mie hidden, or, for an instruction on mie itself, the pending bits)
        bool no_irq_mip = irq < 0 && no_irq && csr_op && (csr == CSR_MIE || csr == CSR_SIE);
        bool hide_mie = irq < 0 && ((csr_op && irq_csr(csr)) || (no_irq && !no_irq_mip));
        if (hide_mie) { mie0 = proc->get_csr(CSR_MIE); proc->put_csr(CSR_MIE, 0); }
        // (SSIP is software's alone, a CSR write's in both: the reference takes it where it would; a core
        //  taking it late is then a mismatch, the check of a CSR write's replay; the other bits come from the
        //  devices and the DUT's time, and only the DUT's interrupt is given)
        else mip->backdoor_write_with_mask(~(reg_t)0, irq >= 0 ? (reg_t)1 << irq : no_irq_mip ? (reg_t)0 : (mip0 & MIP_SSIP));
        mem->dev_load = false;
        mem->no_dev = opc == 0x2f || cbo_zero(r.insn);
        // a trap is seen by mepc / sepc set to this pc: both hold another value before the step (and get back what they
        // held if it is still there; bit 2 differs: with misa.C off they read bit 1 as 0); not for MRET / SRET and the
        // CSR instructions on them, which read them
        bool sent = r.insn != 0x30200073u && r.insn != 0x10200073u && !(csr_op && (csr == CSR_MEPC || csr == CSR_SEPC));
        reg_t m_old = proc->get_csr(CSR_MEPC), s_old = proc->get_csr(CSR_SEPC), m_sv = 0, s_sv = 0;
        if (sent) {
            proc->put_csr(CSR_MEPC, r.pc ^ 4); m_sv = proc->get_csr(CSR_MEPC);
            proc->put_csr(CSR_SEPC, r.pc ^ 4); s_sv = proc->get_csr(CSR_SEPC);
        }
        bool vm = vmem(r.insn);
        std::vector<char*> v_at;
        vst.clear();
        if (vm) {
            v_regs.assign((char*)proc->VU.reg_file, (char*)proc->VU.reg_file + 1024);
            v_start = proc->VU.vstart->read();
            if (r.insn & 0x20) {                              // (256 bytes at most, from vstart's element on)
                v_at.assign(512, nullptr); v_mem.assign(512, 0);
                for (int k = 0; k < 512; k++) {
                    uint64_t pa;
                    if (walk(src + k, false, pa) && (v_at[k] = mem->addr_to_mem(pa))) v_mem[k] = *v_at[k];
                }
            }
        }
        proc->step(1);
        nsteps++;
        if (hide_mie) proc->put_csr(CSR_MIE, mie0);
        else mip->backdoor_write_with_mask(~(reg_t)0, mip0);
        if (proc->is_waiting_for_interrupt()) proc->clear_waiting_for_interrupt();   // (a WFI retired)
        dev_load = mem->dev_load;
        htif_load = false;
        for (auto& m : s->log_mem_read) {
            uint64_t a = std::get<0>(m), e = a + std::get<2>(m);
            if ((a < tohost + 8 && e > tohost) || (a < fromhost + 8 && e > fromhost)) htif_load = true;
        }
        // (minstretcfg's MINH / SINH / UINH, Smcntrpmf, can freeze minstret: then a trap is one that wrote
        //  mcause or scause, step 1.8 K1)
        bool ir_cfg = ((proc->get_csr(CSR_MINSTRETCFG) | ir_cfg0) >> 60) & 7;
        bool cause_w = s->log_reg_write.count(((reg_t)CSR_MCAUSE << 4) | 4) || s->log_reg_write.count(((reg_t)CSR_SCAUSE << 4) | 4);
        bool trap_m = sent && proc->get_csr(CSR_MEPC) == r.pc, trap_s = sent && proc->get_csr(CSR_SEPC) == r.pc;
        if (sent && proc->get_csr(CSR_MEPC) == m_sv) proc->put_csr(CSR_MEPC, m_old);
        if (sent && proc->get_csr(CSR_SEPC) == s_sv) proc->put_csr(CSR_SEPC, s_old);
        if ((proc->get_csr(CSR_MINSTRET) == inst0 && (!ir_cfg || cause_w)) || trap_m || trap_s) {   // a trap, not retired
            // (a trigger's: the handler's first instruction already run, its record kept for the next commit)
            reg_t tv = proc->get_csr(trap_s ? CSR_STVEC : CSR_MTVEC) & ~3ull;
            if ((trap_m || trap_s) && irq < 0 && proc->get_csr(trap_s ? CSR_SCAUSE : CSR_MCAUSE) == 3 && s->pc != tv) {
                pend = Commit{};
                pend.pc = tv; pend.insn = fetch(tv);
                for (auto& w : s->log_reg_write) {
                    unsigned type = w.first & 0xf, reg = (unsigned)(w.first >> 4);
                    if ((type == 0 && reg != 0) || type == 1) { pend.rd = (int)reg; pend.rd_fp = type == 1; pend.rd_val = w.second.v[0]; }
                }
                for (auto& m : s->log_mem_write) {
                    pend.st = true;
                    pend.st_addr = std::get<0>(m); pend.st_data = std::get<1>(m); pend.st_size = std::get<2>(m);
                    pend.st_pa = pa_of(pend.st_addr);
                }
                pend_htif = htif_load; pend_dev = dev_load; htif_load = false; dev_load = false;
                pend_v = true;
            }
            r.trap = true;
            if (vm && !velem(r.insn)) {
                std::memcpy(proc->VU.reg_file, v_regs.data(), 1024);
                if (proc->VU.vstart->read() != v_start) proc->VU.vstart->write_raw(v_start);
                for (size_t k = 0; k < v_at.size(); k++) if (v_at[k]) *v_at[k] = v_mem[k];
            }
            r.cause = (s->prv == PRV_S) ? proc->get_csr(CSR_SCAUSE) : proc->get_csr(CSR_MCAUSE);
            // CBO.ZERO's fault: the given address in tval (the core's, mmRISC-2's and QEMU's choice; Spike's is the block's
            // base, the byte it stored first; the specification names neither, step 1.8 L1)
            if (cbo_zero(r.insn) && (r.cause == 5 || r.cause == 7 || r.cause == 13 || r.cause == 15))
                proc->put_csr(s->prv == PRV_S ? CSR_STVAL : CSR_MTVAL, src);
            return r;
        }
        for (auto& w : s->log_reg_write) {
            unsigned type = w.first & 0xf, reg = (unsigned)(w.first >> 4);
            if ((type == 0 && reg != 0) || type == 1) {
                r.rd = (int)reg; r.rd_fp = type == 1; r.rd_val = w.second.v[0];
            }
        }
        for (auto& m : s->log_mem_write) {
            r.st = true;
            r.st_addr = std::get<0>(m); r.st_data = std::get<1>(m); r.st_size = std::get<2>(m);
            r.st_pa = pa_of(r.st_addr);
        }
        if (vm && r.st) {
            for (auto& m : s->log_mem_write)
                for (unsigned k = 0; k < std::get<2>(m); k++) vst.push_back({pa_of(std::get<0>(m) + k), (uint8_t)(std::get<1>(m) >> 8 * k)});
            r.st = false;                                     // (the core's trace has none)
        }
        // CBO.ZERO: Spike's 64 stores of a byte are one store of 64 zero bytes at the block (lockstep.h)
        if (cbo_zero(r.insn) && r.st) {
            r.st_addr &= ~63ull; r.st_data = 0; r.st_size = 64;
            r.st_pa = pa_of(r.st_addr);
        }
        // the core's legal choices (LockstepCfg)
        auto give = [&](uint64_t v) { if (r.rd > 0) { s->XPR.write(r.rd, v); r.rd_val = v; } };
        if (csr_op && csr == CSR_MISA && c.misa) {
            give(c.misa);
            if (csr_wr) proc->put_csr(CSR_MISA, pre);
        }
        if (csr_op && csr == CSR_MCOUNTINHIBIT && c.mcountinhibit) {
            give(ih);
            if (csr_wr) ih = wval(ih) & c.mcountinhibit;
        }
        if (csr_wr && csr == CSR_MEDELEG && c.medeleg_zero)
            proc->put_csr(CSR_MEDELEG, proc->get_csr(CSR_MEDELEG) & ~c.medeleg_zero);
        if (csr_wr && (csr == CSR_MTVEC || csr == CSR_STVEC) && c.tvec_mode0 && (wval(pre) & 3) >= 2)
            proc->put_csr(csr, wval(pre) & ~3ull);
        if (ir_off && !(csr_wr && csr == CSR_MINSTRET)) {
            // (Spike's minstret write allows for the increment to come: what it holds is read back)
            reg_t want = proc->get_csr(CSR_MINSTRET) - 1;
            proc->put_csr(CSR_MINSTRET, want);
            reg_t got = proc->get_csr(CSR_MINSTRET);
            if (got != want) proc->put_csr(CSR_MINSTRET, want + (want - got));
        }
        htif();
        return r;
    }
};

Lockstep::Lockstep(const LockstepCfg& cfg) : p(new Impl(cfg)) {}
Lockstep::~Lockstep() = default;
bool Lockstep::exited() const { return p->exited; }
int Lockstep::exit_code() const { return p->code; }
uint64_t Lockstep::steps() const { return p->nsteps; }
const std::string& Lockstep::output() const { return p->out; }
Commit Lockstep::step_ref() { return p->step(); }
bool Lockstep::last_dev_load() const { return p->dev_load; }
uint64_t Lockstep::last_dev_pa() const { return p->mem->dev_pa; }
uint64_t Lockstep::last_st_pa() const { return p->last_pa; }

// debug (step 1.8 J1)
uint64_t Lockstep::pc() const { return p->pend_v ? p->pend.pc : p->proc->get_state()->pc; }
bool Lockstep::pending() const { return p->pend_v; }
void Lockstep::set_pc(uint64_t v) { p->proc->get_state()->pc = v; }
uint64_t Lockstep::x(int n) const { return n ? (uint64_t)p->proc->get_state()->XPR[n] : 0; }
void Lockstep::set_x(int n, uint64_t v) { if (n) p->proc->get_state()->XPR.write(n, v); }
uint64_t Lockstep::f(int n) const { return p->proc->get_state()->FPR[n].v[0]; }
void Lockstep::set_f(int n, uint64_t v)
{
    freg_t r; r.v[0] = v; r.v[1] = ~0ull;
    p->proc->get_state()->FPR.write(n, r);
    p->proc->get_state()->sstatus->dirty(SSTATUS_FS);
}
bool Lockstep::peek(uint64_t pa, int size, uint64_t* v) const
{
    char* m = p->mem->addr_to_mem(pa);
    if (!m || !p->mem->addr_to_mem(pa + size - 1)) return false;
    *v = 0; std::memcpy(v, m, size); return true;
}
bool Lockstep::csr(unsigned addr, uint64_t* v) const
{
    auto& m = p->proc->get_state()->csrmap;
    auto i = m.find(addr);
    if (i == m.end()) return false;
    *v = i->second->read(); return true;
}
void Lockstep::set_csr(unsigned addr, uint64_t v) { p->proc->put_csr(addr, v); }
uint32_t Lockstep::next_insn() { return p->fetch(p->proc->get_state()->pc); }
void Lockstep::step_no_irq(bool on) { p->no_irq = on; }
const std::vector<std::pair<uint64_t, uint8_t>>& Lockstep::last_vst() const { return p->vst; }
const uint64_t* Lockstep::vreg(int r) const { return (const uint64_t*)((const char*)p->proc->VU.reg_file + 32 * r); }
bool Lockstep::fs_on() const { return p->proc->get_state()->sstatus->enabled(SSTATUS_FS); }
bool Lockstep::poke(uint64_t pa, int size, uint64_t v)
{
    char* m = p->mem->addr_to_mem(pa);
    if (!m || !p->mem->addr_to_mem(pa + size - 1)) return false;
    std::memcpy(m, &v, size); return true;
}

bool Lockstep::check(const Commit& d, std::string* why)
{
    p->irq = (d.trap && (d.cause >> 63)) ? (int)(d.cause & 63) : -1;
    Commit r = p->step();
    p->irq = -1;
    p->last_pa = r.st ? r.st_pa : d.st_addr;
    auto bad = [&](const std::string& s) {
        if (why) *why = "pc " + hex(r.pc) + ": " + s;
        return false;
    };
    if (d.pc != r.pc) return bad("pc: DUT " + hex(d.pc) + ", reference " + hex(r.pc));
    uint32_t mask = ((r.insn & 3) == 3) ? 0xffffffffu : 0xffffu;
    // (an instruction fetch fault has no instruction: the core gives zeros, this reference's software fetch may read
    // a page the walk refused, as one not accessed: step 1.8 V2)
    // an interrupt taken before an instruction whose fetch faulted: the DUT has none either (its trace: 0 to 3, uop_t.ff)
    bool ifault = r.trap && (r.cause == 1 || r.cause == 12 || (r.cause >> 63 && d.insn <= 3));
    if (!ifault && (d.insn & mask) != r.insn) return bad("instruction: DUT " + hex(d.insn) + ", reference " + hex(r.insn));
    if (d.trap != r.trap) return bad(std::string("trap: DUT ") + (d.trap ? "yes" : "no") + ", reference " + (r.trap ? "yes" : "no") +
                                     " (cause " + hex(d.trap ? d.cause : r.cause) + ")");
    if (r.trap) {
        if (d.cause != r.cause) return bad("cause: DUT " + hex(d.cause) + ", reference " + hex(r.cause));
        return true;
    }
    // a counter read, and a load of tohost or fromhost, take the DUT's value
    unsigned opc = r.insn & 0x7f, f3 = (r.insn >> 12) & 7;
    if (((opc == 0x73 && f3 != 0 && f3 != 4 && (counter_csr(r.insn >> 20) || impl_csr(r.insn >> 20) || irq_csr(r.insn >> 20))) ||
         p->htif_load || p->dev_load) && r.rd > 0 && !r.rd_fp) {
        p->proc->get_state()->XPR.write(r.rd, d.rd_val);
        r.rd_val = d.rd_val;
    }
    if (d.rd_skip) {
        if (d.st || r.st) return bad("a store marked as the first half of a fused pair");
        return true;                                   // the register is compared after the second half
    }
    // an FP load from a device (P1 S4.2): the DUT's value too, but its boxing the reference's
    if (p->dev_load && r.rd_fp && d.rd_fp && d.rd == r.rd && (d.rd_val & r.rd_val) == r.rd_val) {
        set_f(r.rd, d.rd_val);
        r.rd_val = d.rd_val;
    }
    if (d.rd != r.rd || (r.rd >= 0 && d.rd_fp != r.rd_fp))
        return bad("register written: DUT " + std::string(d.rd_fp ? "f" : "x") + std::to_string(d.rd) +
                   ", reference " + (r.rd_fp ? "f" : "x") + std::to_string(r.rd));
    if (r.rd >= 0 && d.rd_val != r.rd_val)
        return bad("value of " + std::string(r.rd_fp ? "f" : "x") + std::to_string(r.rd) + ": DUT " +
                   hex(d.rd_val) + ", reference " + hex(r.rd_val));
    if (d.st != r.st) return bad(std::string("store: DUT ") + (d.st ? "yes" : "no") + ", reference " + (r.st ? "yes" : "no"));
    if (r.st) {
        uint64_t m = r.st_size >= 8 ? ~0ull : ((1ull << (8 * r.st_size)) - 1);
        if (d.st_addr != r.st_addr || d.st_size != r.st_size || ((d.st_data ^ r.st_data) & m))
            return bad("store: DUT " + hex(d.st_addr) + "/" + std::to_string(d.st_size) + "/" + hex(d.st_data & m) +
                       ", reference " + hex(r.st_addr) + "/" + std::to_string(r.st_size) + "/" + hex(r.st_data & m));
    }
    return true;
}
