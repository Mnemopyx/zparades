// What OCCT calls back while it works, by hand: classes of its own to derive
// from, which the generated bindings (direct.cpp) cannot make. Each is a
// thin face on a C function; hooks.zig is the Zig side, and calls these
// inside the bindings' catch frame.

#include <cstdint>
#include <ostream>
#include <streambuf>
#include <Message_ProgressIndicator.hxx>
#include <Message_ProgressRange.hxx>
#include <STEPCAFControl_Writer.hxx>
#include <StepData_Protocol.hxx>
#include <StepData_StepModel.hxx>
#include <StepData_StepWriter.hxx>
#include <StepData_WriterLib.hxx>

namespace {

using Asked = bool (*)(void *ctx);
using Taken = bool (*)(void *ctx, const char *bytes, size_t n);

// Asks whether to stop wherever OCCT looks whether its user broke off.
class Asking : public Message_ProgressIndicator {
public:
    Asking(Asked asked, void *ctx) : asked_(asked), ctx_(ctx) {}

protected:
    bool UserBreak() override { return asked_(ctx_); }
    void Show(const Message_ProgressScope &, const bool) override {}

private:
    Asked asked_;
    void *ctx_;
};

// Bytes written, handed on; once one is refused the stream is bad, and
// writes nothing more.
class Handing : public std::streambuf {
public:
    Handing(Taken taken, void *ctx) : taken_(taken), ctx_(ctx) { setp(buf_, buf_ + sizeof buf_); }

protected:
    int_type overflow(int_type c) override {
        if (!give()) return traits_type::eof();
        if (!traits_type::eq_int_type(c, traits_type::eof())) {
            *pptr() = traits_type::to_char_type(c);
            pbump(1);
        }
        return traits_type::not_eof(c);
    }
    int sync() override { return give() ? 0 : -1; }

private:
    bool give() {
        const size_t n = pptr() - pbase();
        setp(buf_, buf_ + sizeof buf_);
        return n == 0 || taken_(ctx_, buf_, n);
    }
    Taken taken_;
    void *ctx_;
    char buf_[1 << 16];
};

} // namespace

extern "C" void zparades_occt_asking(opencascade::handle<Message_ProgressIndicator> *ret, Asked asked, void *ctx) {
    new (ret) opencascade::handle<Message_ProgressIndicator>(new Asking(asked, ctx));
}

extern "C" void zparades_occt_asking_start(Message_ProgressRange *ret, const opencascade::handle<Message_ProgressIndicator> *p) {
    new (ret) Message_ProgressRange(Message_ProgressIndicator::Start(*p));
}

extern "C" void zparades_occt_asking_end(opencascade::handle<Message_ProgressIndicator> *p) {
    p->~handle();
}

// The healing done on shapes as they are written: bits of
// ShapeProcess::Operation.
extern "C" void zparades_occt_step_healing(STEPCAFControl_Writer *w, uint32_t bits) {
    w->SetShapeProcessFlags(ShapeProcess::OperationsFlags(bits));
}

// What was transferred, written; IFSelect_RetDone when it was. As
// STEPControl_Writer::WriteStream does it, but asking as it goes over the
// model's entities (hundreds of thousands): `taken` is given nothing there,
// and refuses when it is to stop.
extern "C" int zparades_occt_step_write(STEPCAFControl_Writer *w, Taken taken, void *ctx) {
    const auto model = w->ChangeWriter().Model();
    if (model.IsNull()) return IFSelect_RetFail;
    const auto protocol = occ::down_cast<StepData_Protocol>(model->Protocol());
    if (protocol.IsNull()) return IFSelect_RetFail;
    StepData_StepWriter sw(model);
    sw.SendModel(protocol, true);
    StepData_WriterLib lib(protocol);
    sw.SendData();
    for (int i = 1, n = model->NbEntities(); i <= n; i++) {
        if (i % 256 == 0 && !taken(ctx, "", 0)) return IFSelect_RetStop;
        sw.SendEntity(i, lib);
    }
    sw.EndSec();
    sw.EndFile();
    Handing buf(taken, ctx);
    std::ostream out(&buf);
    // (SendModel leaves this out with the header alone.)
    out << "ISO-10303-21;\n";
    const bool ok = sw.Print(out);
    out.flush();
    return !out.good() ? IFSelect_RetStop : ok ? IFSelect_RetDone : IFSelect_RetFail;
}
