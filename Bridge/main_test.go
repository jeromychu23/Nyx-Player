package main

import (
	"bufio"
	"bytes"
	"context"
	"encoding/binary"
	"encoding/json"
	"errors"
	"io"
	"net"
	"os"
	"path/filepath"
	"strconv"
	"strings"
	"sync"
	"sync/atomic"
	"testing"
	"time"

	"google.golang.org/grpc"
	"google.golang.org/grpc/codes"
	"google.golang.org/grpc/metadata"
	"google.golang.org/grpc/status"
	"google.golang.org/protobuf/types/known/emptypb"
	pb "nyx-android-bridge/internal/emulatorpb"
)

type fakeClient struct {
	selection string
	touch     *pb.TouchEvent
	key       *pb.KeyboardEvent
	keys      []*pb.KeyboardEvent
	wheel     *pb.WheelEvent
	clipboard *pb.ClipData
}

func (f *fakeClient) SendTouch(_ context.Context, event *pb.TouchEvent, _ ...grpc.CallOption) (*emptypb.Empty, error) {
	f.touch = event
	return &emptypb.Empty{}, nil
}

func (f *fakeClient) SendKey(_ context.Context, event *pb.KeyboardEvent, _ ...grpc.CallOption) (*emptypb.Empty, error) {
	if event.Key == "c" && f.selection != "" {
		f.clipboard = &pb.ClipData{Text: f.selection}
	}
	f.key = event
	f.keys = append(f.keys, event)
	return &emptypb.Empty{}, nil
}

func (f *fakeClient) InjectWheel(context.Context, ...grpc.CallOption) (grpc.ClientStreamingClient[pb.WheelEvent, emptypb.Empty], error) {
	return &fakeWheelStream{client: f}, nil
}

func (f *fakeClient) SetClipboard(_ context.Context, data *pb.ClipData, _ ...grpc.CallOption) (*emptypb.Empty, error) {
	f.clipboard = data
	return &emptypb.Empty{}, nil
}

type fakeWheelStream struct{ client *fakeClient }

func (f *fakeClient) GetClipboard(context.Context, *emptypb.Empty, ...grpc.CallOption) (*pb.ClipData, error) {
	return f.clipboard, nil
}

// Model a busy guest that reads the clipboard well after Ctrl+V returns.
type delayedReader struct {
	fakeClient
	readAt time.Time
}

func (f *delayedReader) SendKey(ctx context.Context, event *pb.KeyboardEvent, opts ...grpc.CallOption) (*emptypb.Empty, error) {
	if event.Key == "v" {
		f.readAt = time.Now().Add(150 * time.Millisecond)
	}
	return f.fakeClient.SendKey(ctx, event, opts...)
}

func (f *delayedReader) SetClipboard(ctx context.Context, data *pb.ClipData, opts ...grpc.CallOption) (*emptypb.Empty, error) {
	if time.Now().Before(f.readAt) {
		return nil, errors.New("guest has not consumed the previous paste")
	}
	return f.fakeClient.SetClipboard(ctx, data, opts...)
}

func TestConsecutivePastePreservesPendingGuestRead(t *testing.T) {
	client := &delayedReader{}
	input := `{"type":"paste","text":"第"}
{"type":"paste","text":"一"}`
	if err := processCommands(context.Background(), bufio.NewScanner(strings.NewReader(input)), client, nil); err != nil {
		t.Fatal(err)
	}
	if len(client.keys) != 6 || client.clipboard.GetText() != "一" {
		t.Fatal("expected two complete paste shortcuts and the final clip")
	}
}

func TestCopyOnlyReturnsChangedBoundedSelection(t *testing.T) {
	for _, selection := range []string{"  繁體中文🙂\n", "old", "", strings.Repeat("x", 16385)} {
		client := &fakeClient{clipboard: &pb.ClipData{Text: "old"}, selection: selection}
		ctx, cancel := context.WithTimeout(context.Background(), 150*time.Millisecond)
		var out bytes.Buffer
		err := copyToHost(ctx, client, &out)
		cancel()
		if selection == "  繁體中文🙂\n" {
			if err != nil || out.String() != selection {
				t.Fatal("selection was not preserved")
			}
		} else if err == nil || out.Len() != 0 {
			t.Fatal("stale or oversized clipboard leaked")
		}
	}
}

func (f *fakeWheelStream) Send(event *pb.WheelEvent) error     { f.client.wheel = event; return nil }
func (*fakeWheelStream) CloseAndRecv() (*emptypb.Empty, error) { return &emptypb.Empty{}, nil }
func (*fakeWheelStream) Header() (metadata.MD, error)          { return nil, nil }
func (*fakeWheelStream) Trailer() metadata.MD                  { return nil }
func (*fakeWheelStream) CloseSend() error                      { return nil }
func (*fakeWheelStream) Context() context.Context              { return context.Background() }
func (*fakeWheelStream) SendMsg(any) error                     { return nil }
func (*fakeWheelStream) RecvMsg(any) error                     { return io.EOF }

type integrationServer struct {
	pb.UnimplementedEmulatorControllerServer
}

func (*integrationServer) StreamScreenshot(request *pb.ImageFormat, stream grpc.ServerStreamingServer[pb.Image]) error {
	values, ok := metadata.FromIncomingContext(stream.Context())
	if !ok || len(values.Get("authorization")) != 1 || values.Get("authorization")[0] != "Bearer integration-token" {
		return status.Error(codes.Unauthenticated, "missing token")
	}
	if request.GetFormat() != pb.ImageFormat_RGBA8888 || request.GetWidth() != 2 || request.GetHeight() != 1 {
		return status.Error(codes.InvalidArgument, "unexpected format")
	}
	if err := stream.Send(&pb.Image{Format: &pb.ImageFormat{Format: pb.ImageFormat_RGBA8888, Width: 2, Height: 1}}); err != nil {
		return err
	}
	if err := stream.Send(&pb.Image{Format: &pb.ImageFormat{Format: pb.ImageFormat_RGBA8888, Width: 2, Height: 1}, Image: []byte{1, 2, 3, 4, 5, 6, 7, 8}}); err != nil {
		return err
	}
	<-stream.Context().Done()
	return stream.Context().Err()
}

type signalingWriter struct {
	mu    sync.Mutex
	data  bytes.Buffer
	wrote chan struct{}
	once  sync.Once
}

func (w *signalingWriter) Write(value []byte) (int, error) {
	w.mu.Lock()
	defer w.mu.Unlock()
	count, err := w.data.Write(value)
	if w.data.Len() >= 16 {
		w.once.Do(func() { close(w.wrote) })
	}
	return count, err
}

func (w *signalingWriter) Bytes() []byte {
	w.mu.Lock()
	defer w.mu.Unlock()
	return append([]byte(nil), w.data.Bytes()...)
}

func TestWriteFrameUsesReturnedDimensions(t *testing.T) {
	image := &pb.Image{
		Format: &pb.ImageFormat{Width: 2, Height: 1, Format: pb.ImageFormat_RGBA8888},
		Image:  []byte{1, 2, 3, 4, 5, 6, 7, 8},
	}
	var output bytes.Buffer
	if err := writeFrame(&output, image, 1920, 1080); err != nil {
		t.Fatal(err)
	}
	got := output.Bytes()
	if binary.LittleEndian.Uint32(got[0:4]) != 2 || binary.LittleEndian.Uint32(got[4:8]) != 1 {
		t.Fatalf("unexpected header: %v", got[:8])
	}
	if !bytes.Equal(got[8:], image.Image) {
		t.Fatalf("unexpected pixels: %v", got[8:])
	}
}

func TestWriteFrameRejectsUnsafeFrames(t *testing.T) {
	tests := []struct {
		name  string
		image *pb.Image
	}{
		{"missing dimensions", &pb.Image{Image: []byte{1, 2, 3, 4}}},
		{"larger than request", &pb.Image{Format: &pb.ImageFormat{Width: 3, Height: 1}, Image: make([]byte, 12)}},
		{"short pixels", &pb.Image{Format: &pb.ImageFormat{Width: 2, Height: 1}, Image: make([]byte, 7)}},
		{"long pixels", &pb.Image{Format: &pb.ImageFormat{Width: 2, Height: 1}, Image: make([]byte, 9)}},
	}
	for _, test := range tests {
		t.Run(test.name, func(t *testing.T) {
			if err := writeFrame(&bytes.Buffer{}, test.image, 2, 1); err == nil {
				t.Fatal("expected an error")
			}
		})
	}
}

func TestWriteFrameTreatsEmptyPayloadAsRecoverable(t *testing.T) {
	var output bytes.Buffer
	err := writeFrame(&output, &pb.Image{Format: &pb.ImageFormat{Width: 2, Height: 1}}, 2, 1)
	if !errors.Is(err, errEmptyFrame) {
		t.Fatalf("got %v, want errEmptyFrame", err)
	}
	if output.Len() != 0 {
		t.Fatalf("empty frame wrote %d bytes", output.Len())
	}
}

func TestWriteFrameAcceptsRotatedDimensions(t *testing.T) {
	image := &pb.Image{Format: &pb.ImageFormat{Width: 1, Height: 2}, Image: make([]byte, 8)}
	if err := writeFrame(&bytes.Buffer{}, image, 2, 1); err != nil {
		t.Fatal(err)
	}
}

func TestBearerTokenMetadata(t *testing.T) {
	metadata, err := (bearerToken{value: "secret"}).GetRequestMetadata(context.Background())
	if err != nil {
		t.Fatal(err)
	}
	if metadata["authorization"] != "Bearer secret" {
		t.Fatalf("unexpected metadata: %q", metadata["authorization"])
	}
	if strings.Contains(sanitizeError(context.Canceled), "secret") {
		t.Fatal("error sanitizer leaked token")
	}
}

func TestNormalizeKey(t *testing.T) {
	for input, want := range map[string]string{"Home": "GoHome", "Back": "GoBack", "Enter": "Enter"} {
		if got := normalizeKey(input); got != want {
			t.Fatalf("normalizeKey(%q) = %q, want %q", input, got, want)
		}
	}
}

func TestDispatchCommands(t *testing.T) {
	client := &fakeClient{}
	if err := dispatchCommand(context.Background(), client, command{Type: "touch", X: 12, Y: 34, Down: true}); err != nil {
		t.Fatal(err)
	}
	if got := client.touch.GetTouches()[0]; got.GetX() != 12 || got.GetY() != 34 || got.GetPressure() != 1024 {
		t.Fatalf("unexpected touch: %+v", got)
	}
	if err := dispatchCommand(context.Background(), client, command{Type: "key", Key: "Home", Action: "press"}); err != nil {
		t.Fatal(err)
	}
	if client.key.GetKey() != "GoHome" || client.key.GetEventType() != pb.KeyboardEvent_keypress {
		t.Fatalf("unexpected key: %+v", client.key)
	}
	if err := dispatchCommand(context.Background(), client, command{Type: "wheel", DY: 120}); err != nil {
		t.Fatal(err)
	}
	if client.wheel.GetDy() != 120 {
		t.Fatalf("unexpected wheel: %+v", client.wheel)
	}
	if err := dispatchCommand(context.Background(), client, command{
		Type: "touch",
		ID:   2,
		X:    100,
		Y:    200,
		Down: true,
	}); err != nil {
		t.Fatal(err)
	}
	if got := client.touch.GetTouches()[0]; got.GetIdentifier() != 2 || got.GetX() != 100 || got.GetPressure() != 1024 {
		t.Fatalf("unexpected multi-touch id: %+v", got)
	}
	if err := dispatchCommand(context.Background(), client, command{
		Type: "touch",
		ID:   10,
		X:    100,
		Y:    200,
		Down: true,
	}); err == nil {
		t.Fatal("expected out-of-range touch id to fail")
	}
	client.keys = nil
	if err := dispatchCommand(context.Background(), client, command{Type: "paste", Text: "繁體中文測試"}); err != nil {
		t.Fatal(err)
	}
	if client.clipboard.GetText() != "繁體中文測試" || len(client.keys) != 3 {
		t.Fatalf("unexpected paste behavior: clip=%v keys=%d", client.clipboard, len(client.keys))
	}
	if client.keys[0].GetKey() != "Control" || client.keys[0].GetEventType() != pb.KeyboardEvent_keydown ||
		client.keys[1].GetKey() != "v" || client.keys[2].GetEventType() != pb.KeyboardEvent_keyup {
		t.Fatalf("unexpected paste key sequence: %+v", client.keys)
	}
}

func TestSupportedText(t *testing.T) {
	for _, value := range []string{"hello", "line one\nline two", "tab\tvalue", "~"} {
		if !isSupportedText(value) {
			t.Fatalf("expected %q to be supported", value)
		}
	}
	for _, value := range []string{"中文", "é", "emoji🙂", "nul\x00"} {
		if isSupportedText(value) {
			t.Fatalf("expected %q to be rejected", value)
		}
		client := &fakeClient{}
		if err := dispatchCommand(context.Background(), client, command{Type: "text", Text: value}); err == nil {
			t.Fatalf("expected %q dispatch to fail", value)
		}
		if client.key != nil {
			t.Fatalf("unsupported %q reached gRPC client", value)
		}
	}
}

func TestValidateDimensions(t *testing.T) {
	if err := validateDimensions(1920, 1080); err != nil {
		t.Fatal(err)
	}
	for _, dimensions := range [][2]uint{{0, 1}, {1, 0}, {8193, 1}, {1, 8193}} {
		if err := validateDimensions(dimensions[0], dimensions[1]); err == nil {
			t.Fatalf("expected dimensions %v to fail", dimensions)
		}
	}
}

func TestFramePolicyAbsorbsVSyncJitterWithoutIncreasingRate(t *testing.T) {
	for _, hz := range []int{60, 120} {
		policy := newFramePolicy(60)
		count := 0
		for i := 0; i < hz; i++ {
			now := time.Unix(100, int64(i)*int64(time.Second)/int64(hz))
			if hz == 60 && i%2 != 0 {
				now = now.Add(9 * time.Millisecond)
			}
			if policy.canEmit(now) {
				policy.markFrame(now)
				count++
			}
		}
		if count != 60 {
			t.Fatalf("%d Hz: emitted %d frames, expected 60", hz, count)
		}
	}
}

func TestFramePolicyThrottlesAndTransitions(t *testing.T) {
	policy := newFramePolicy(60)
	start := time.Unix(100, 0)
	if policy.delay(start) != 0 {
		t.Fatal("first foreground frame was delayed")
	}
	policy.markFrame(start)
	if policy.delay(start.Add(10*time.Millisecond)) <= 0 {
		t.Fatal("foreground limiter did not enforce 60 FPS")
	}
	if policy.delay(start.Add(17*time.Millisecond)) != 0 {
		t.Fatal("foreground limiter did not release the next frame")
	}
	if err := policy.configure(false, 0); err != nil {
		t.Fatal(err)
	}
	select {
	case <-policy.changed:
	default:
		t.Fatal("policy transition did not wake the receiver")
	}
	if policy.delay(start.Add(18*time.Millisecond)) != 0 {
		t.Fatal("first background frame was delayed")
	}
	policy.markFrame(start.Add(18 * time.Millisecond))
	if policy.delay(start.Add(150*time.Millisecond)) <= 0 {
		t.Fatal("background limiter did not enforce 5 FPS")
	}
	if policy.delay(start.Add(218*time.Millisecond)) != 0 {
		t.Fatal("background limiter did not release the next frame")
	}
	if err := policy.configure(true, 121); err == nil {
		t.Fatal("expected invalid foreground FPS to fail")
	}
}

func TestVideoCommandChangesActiveFramePolicy(t *testing.T) {
	policy := newFramePolicy(60)
	active := false
	value := command{Type: "video", Active: &active, FPS: 30}
	data, err := json.Marshal(value)
	if err != nil {
		t.Fatal(err)
	}
	scanner := bufio.NewScanner(strings.NewReader(string(data) + "\n"))
	if err := processCommands(context.Background(), scanner, &fakeClient{}, policy); err != nil {
		t.Fatal(err)
	}
	policy.mu.Lock()
	defer policy.mu.Unlock()
	if policy.mode != modeBackground || policy.foregroundFPS != 30 {
		t.Fatalf("unexpected policy: mode=%v fps=%d", policy.mode, policy.foregroundFPS)
	}
}

func TestVideoCommandSupportsThreeStageModes(t *testing.T) {
	policy := newFramePolicy(60)
	input := strings.Join([]string{
		`{"type":"video","mode":"paused","fps":60}`,
		`{"type":"video","mode":"background"}`,
		`{"type":"video","mode":"active","fps":90}`,
	}, "\n") + "\n"
	scanner := bufio.NewScanner(strings.NewReader(input))
	if err := processCommands(context.Background(), scanner, &fakeClient{}, policy); err != nil {
		t.Fatal(err)
	}
	policy.mu.Lock()
	defer policy.mu.Unlock()
	if policy.mode != modeActive || policy.foregroundFPS != 90 {
		t.Fatalf("unexpected policy after transitions: mode=%v fps=%d", policy.mode, policy.foregroundFPS)
	}
	bad := bufio.NewScanner(strings.NewReader(`{"type":"video","mode":"bogus"}` + "\n"))
	if err := processCommands(context.Background(), bad, &fakeClient{}, policy); err == nil {
		t.Fatal("expected invalid video mode to fail")
	}
}

type failedVideoClient struct {
	calls int
}

func (c *failedVideoClient) StreamScreenshot(context.Context, *pb.ImageFormat, ...grpc.CallOption) (grpc.ServerStreamingClient[pb.Image], error) {
	c.calls++
	return nil, errors.New("disconnected")
}

func (c *failedVideoClient) GetScreenshot(context.Context, *pb.ImageFormat, ...grpc.CallOption) (*pb.Image, error) {
	c.calls++
	return nil, errors.New("disconnected")
}

func TestVideoFailureDoesNotSpin(t *testing.T) {
	for _, mode := range []videoMode{modeActive, modeBackground} {
		policy := newFramePolicy(60)
		_ = policy.configureMode(mode, 60)
		client := &failedVideoClient{}
		ctx, cancel := context.WithTimeout(context.Background(), 100*time.Millisecond)
		err := streamVideoLoop(ctx, client, io.Discard, streamConfig{}, policy)
		cancel()
		if err == nil || client.calls != 1 {
			t.Fatalf("mode %v: expected one failed call, got %d, err=%v", mode, client.calls, err)
		}
	}
}

type mmapIntegrationServer struct {
	pb.UnimplementedEmulatorControllerServer
	rejectMMAP       bool
	streamCalls      atomic.Int32
	activeStreams    atomic.Int32
	getScreenshotCnt atomic.Int32
	lastHandle       sync.Mutex
	seenHandle       string
	streamStarted    chan struct{}
	streamCanceled   chan struct{}
	keyReceived      chan struct{}
	framesCh         chan uint32
}

func (s *mmapIntegrationServer) SendKey(context.Context, *pb.KeyboardEvent) (*emptypb.Empty, error) {
	if s.keyReceived != nil {
		select {
		case s.keyReceived <- struct{}{}:
		default:
		}
	}
	return &emptypb.Empty{}, nil
}

func (s *mmapIntegrationServer) StreamScreenshot(request *pb.ImageFormat, stream grpc.ServerStreamingServer[pb.Image]) error {
	s.streamCalls.Add(1)
	s.activeStreams.Add(1)
	defer func() {
		s.activeStreams.Add(-1)
		if s.streamCanceled != nil {
			select {
			case s.streamCanceled <- struct{}{}:
			default:
			}
		}
	}()

	transport := request.GetTransport()
	if transport != nil && transport.GetChannel() == pb.ImageTransport_MMAP {
		s.lastHandle.Lock()
		s.seenHandle = transport.GetHandle()
		s.lastHandle.Unlock()
		if s.rejectMMAP {
			return status.Error(codes.InvalidArgument, "mmap unsupported")
		}
		path := strings.TrimPrefix(transport.GetHandle(), "file://")
		pixels := []byte{10, 20, 30, 255, 40, 50, 60, 255}
		if err := os.WriteFile(path, pixels, 0o600); err != nil {
			return status.Errorf(codes.Internal, "write mmap: %v", err)
		}
		if s.streamStarted != nil {
			select {
			case s.streamStarted <- struct{}{}:
			default:
			}
		}
		if s.framesCh != nil {
			for {
				select {
				case <-stream.Context().Done():
					return stream.Context().Err()
				case seq := <-s.framesCh:
					if err := stream.Send(&pb.Image{
						Format: &pb.ImageFormat{
							Format:    pb.ImageFormat_RGBA8888,
							Width:     2,
							Height:    1,
							Transport: transport,
						},
						Seq: seq,
					}); err != nil {
						return err
					}
				}
			}
		}
		if err := stream.Send(&pb.Image{
			Format: &pb.ImageFormat{
				Format:    pb.ImageFormat_RGBA8888,
				Width:     2,
				Height:    1,
				Transport: transport,
			},
			Seq: 7,
		}); err != nil {
			return err
		}
		<-stream.Context().Done()
		return stream.Context().Err()
	}

	if err := stream.Send(&pb.Image{
		Format: &pb.ImageFormat{Format: pb.ImageFormat_RGBA8888, Width: 2, Height: 1},
		Image:  []byte{9, 8, 7, 6, 5, 4, 3, 2},
		Seq:    11,
	}); err != nil {
		return err
	}
	<-stream.Context().Done()
	return stream.Context().Err()
}

func (s *mmapIntegrationServer) GetScreenshot(ctx context.Context, request *pb.ImageFormat) (*pb.Image, error) {
	s.getScreenshotCnt.Add(1)
	return &pb.Image{
		Format: &pb.ImageFormat{Format: pb.ImageFormat_RGBA8888, Width: 2, Height: 1},
		Image:  []byte{1, 1, 1, 255, 2, 2, 2, 255},
		Seq:    99,
	}, nil
}

type byteWaitWriter struct {
	mu     sync.Mutex
	data   bytes.Buffer
	notify chan struct{}
}

func (w *byteWaitWriter) Write(p []byte) (int, error) {
	w.mu.Lock()
	n, err := w.data.Write(p)
	w.mu.Unlock()
	select {
	case w.notify <- struct{}{}:
	default:
	}
	return n, err
}

func (w *byteWaitWriter) waitLen(t *testing.T, want int) []byte {
	t.Helper()
	deadline := time.After(5 * time.Second)
	for {
		w.mu.Lock()
		if w.data.Len() >= want {
			out := append([]byte(nil), w.data.Bytes()...)
			w.mu.Unlock()
			return out
		}
		w.mu.Unlock()
		select {
		case <-w.notify:
		case <-deadline:
			t.Fatalf("timed out waiting for %d bytes", want)
		}
	}
}

func decodeV2Header(t *testing.T, buf []byte) (seq, width, height, stride, flags uint32) {
	t.Helper()
	if len(buf) < frameV2HeadSize {
		t.Fatalf("short header: %d bytes", len(buf))
	}
	if got := binary.LittleEndian.Uint32(buf[0:4]); got != frameV2Magic {
		t.Fatalf("unexpected v2 magic: %#x", got)
	}
	return binary.LittleEndian.Uint32(buf[4:8]),
		binary.LittleEndian.Uint32(buf[8:12]),
		binary.LittleEndian.Uint32(buf[12:16]),
		binary.LittleEndian.Uint32(buf[16:20]),
		binary.LittleEndian.Uint32(buf[20:24])
}

func TestMMAPZeroCopyAndThreeStageSleepLifecycle(t *testing.T) {
	listener, err := net.Listen("tcp4", "127.0.0.1:0")
	if err != nil {
		t.Fatal(err)
	}
	srv := &mmapIntegrationServer{
		streamStarted:  make(chan struct{}, 4),
		streamCanceled: make(chan struct{}, 4),
		keyReceived:    make(chan struct{}, 4),
		framesCh:       make(chan uint32, 16),
	}
	grpcServer := grpc.NewServer()
	pb.RegisterEmulatorControllerServer(grpcServer, srv)
	go func() { _ = grpcServer.Serve(listener) }()
	t.Cleanup(func() {
		grpcServer.Stop()
		_ = listener.Close()
	})

	mmapPath := filepath.Join(t.TempDir(), "frame.shm")
	inputReader, inputWriter := io.Pipe()
	output := &byteWaitWriter{notify: make(chan struct{}, 16)}
	result := make(chan error, 1)
	port := listener.Addr().(*net.TCPAddr).Port
	go func() {
		result <- run([]string{"--port", strconv.Itoa(port), "--width", "2", "--height", "1", "--mmap", mmapPath}, inputReader, output)
	}()

	_, _ = io.WriteString(inputWriter, "tok\n")
	select {
	case <-srv.streamStarted:
	case <-time.After(3 * time.Second):
		t.Fatal("timed out waiting for MMAP StreamScreenshot")
	}
	srv.framesCh <- 7
	raw := output.waitLen(t, frameV2HeadSize)
	seq, w, h, stride, flags := decodeV2Header(t, raw[:frameV2HeadSize])
	if seq != 7 || w != 2 || h != 1 || stride != 8 || flags != frameFlagMMAP {
		t.Fatalf("unexpected v2 MMAP header: seq=%d w=%d h=%d stride=%d flags=%d", seq, w, h, stride, flags)
	}
	if len(raw) != frameV2HeadSize {
		t.Fatalf("MMAP frame should not send inline pixels, got %d bytes", len(raw))
	}
	info, err := os.Stat(mmapPath)
	if err != nil || info.Mode().Perm() != 0o600 {
		t.Fatalf("expected 0600 mmap file, err=%v mode=%v", err, info)
	}

	_, _ = io.WriteString(inputWriter, `{"type":"video","mode":"background"}`+"\n"+`{"type":"key","key":"Enter","action":"press"}`+"\n")
	select {
	case <-srv.keyReceived:
	case <-time.After(3 * time.Second):
		t.Fatal("timed out waiting for background mode switch")
	}
	if srv.activeStreams.Load() != 1 || srv.streamCalls.Load() != 1 || srv.getScreenshotCnt.Load() != 0 {
		t.Fatalf("expected existing StreamScreenshot to remain open in background: active=%d calls=%d getScreenshot=%d",
			srv.activeStreams.Load(), srv.streamCalls.Load(), srv.getScreenshotCnt.Load())
	}

	burstStart := time.Now()
	for _, nextSeq := range []uint32{7, 8, 9, 10, 11, 11} {
		srv.framesCh <- nextSeq
	}
	raw2 := output.waitLen(t, frameV2HeadSize*2)
	seq2, _, _, _, flags2 := decodeV2Header(t, raw2[frameV2HeadSize:frameV2HeadSize*2])
	if seq2 != 8 || flags2 != frameFlagMMAP {
		t.Fatalf("expected duplicate seq 7 skipped and seq 8 emitted via MMAP: seq=%d flags=%d", seq2, flags2)
	}

	raw3 := output.waitLen(t, frameV2HeadSize*3)
	elapsed := time.Since(burstStart)
	seq3, _, _, _, flags3 := decodeV2Header(t, raw3[frameV2HeadSize*2:frameV2HeadSize*3])
	if seq3 != 11 || flags3 != frameFlagMMAP {
		t.Fatalf("expected trailing resting frame seq 11 via MMAP: seq=%d flags=%d", seq3, flags3)
	}
	if elapsed < 130*time.Millisecond {
		t.Fatalf("expected background frame throttling (~200ms at 5 FPS), got %v", elapsed)
	}
	if len(raw3) != frameV2HeadSize*3 {
		t.Fatalf("expected zero inline pixels across MMAP headers, got %d bytes", len(raw3))
	}
	if srv.activeStreams.Load() != 1 || srv.streamCalls.Load() != 1 || srv.getScreenshotCnt.Load() != 0 {
		t.Fatalf("expected single MMAP stream with zero GetScreenshot polling: active=%d calls=%d getScreenshot=%d",
			srv.activeStreams.Load(), srv.streamCalls.Load(), srv.getScreenshotCnt.Load())
	}

	_, _ = io.WriteString(inputWriter, `{"type":"video","mode":"paused"}`+"\n")
	select {
	case <-srv.streamCanceled:
	case <-time.After(3 * time.Second):
		t.Fatal("StreamScreenshot was not cancelled when paused")
	}
	if srv.activeStreams.Load() != 0 {
		t.Fatalf("expected 0 active streams while paused, got %d", srv.activeStreams.Load())
	}

	_, _ = io.WriteString(inputWriter, `{"type":"video","mode":"background"}`+"\n")
	select {
	case <-srv.streamStarted:
	case <-time.After(3 * time.Second):
		t.Fatal("StreamScreenshot did not reconnect on paused -> background")
	}
	if srv.activeStreams.Load() != 1 || srv.streamCalls.Load() != 2 || srv.getScreenshotCnt.Load() != 0 {
		t.Fatalf("unexpected stream state after paused -> background: active=%d calls=%d getScreenshot=%d",
			srv.activeStreams.Load(), srv.streamCalls.Load(), srv.getScreenshotCnt.Load())
	}
	srv.framesCh <- 12
	raw4 := output.waitLen(t, frameV2HeadSize*4)
	seq4, _, _, _, flags4 := decodeV2Header(t, raw4[frameV2HeadSize*3:frameV2HeadSize*4])
	if seq4 != 12 || flags4 != frameFlagMMAP {
		t.Fatalf("expected MMAP frame seq 12 on background reconnect: seq=%d flags=%d", seq4, flags4)
	}

	_, _ = io.WriteString(inputWriter, `{"type":"video","mode":"active"}`+"\n"+`{"type":"key","key":"Enter","action":"press"}`+"\n")
	select {
	case <-srv.keyReceived:
	case <-time.After(3 * time.Second):
		t.Fatal("timed out waiting for active mode switch")
	}
	if srv.activeStreams.Load() != 1 || srv.streamCalls.Load() != 2 || srv.getScreenshotCnt.Load() != 0 {
		t.Fatalf("expected background -> active to keep existing StreamScreenshot: active=%d calls=%d getScreenshot=%d",
			srv.activeStreams.Load(), srv.streamCalls.Load(), srv.getScreenshotCnt.Load())
	}

	_, _ = io.WriteString(inputWriter, `{"type":"quit"}`+"\n")
	_ = inputWriter.Close()
	select {
	case err := <-result:
		if err != nil {
			t.Fatal(err)
		}
	case <-time.After(5 * time.Second):
		t.Fatal("timed out waiting for shutdown")
	}
	if _, err := os.Stat(mmapPath); !os.IsNotExist(err) {
		t.Fatalf("expected mmap file to be removed on exit, err=%v", err)
	}
}

type chanScreenshotStream struct {
	grpc.ServerStreamingClient[pb.Image]
	ctx    context.Context
	frames <-chan *pb.Image
}

func (s *chanScreenshotStream) Recv() (*pb.Image, error) {
	select {
	case <-s.ctx.Done():
		return nil, s.ctx.Err()
	case img, ok := <-s.frames:
		if !ok {
			return nil, io.EOF
		}
		return img, nil
	}
}

type chanVideoClient struct {
	frames chan *pb.Image
}

func (c *chanVideoClient) StreamScreenshot(ctx context.Context, _ *pb.ImageFormat, _ ...grpc.CallOption) (grpc.ServerStreamingClient[pb.Image], error) {
	return &chanScreenshotStream{ctx: ctx, frames: c.frames}, nil
}

func TestBackgroundToActiveImmediatelyFlushesPendingFrame(t *testing.T) {
	policy := newFramePolicy(60)
	if err := policy.configureMode(modeBackground, 60); err != nil {
		t.Fatal(err)
	}
	client := &chanVideoClient{frames: make(chan *pb.Image)}
	output := &byteWaitWriter{notify: make(chan struct{}, 16)}
	cfg := streamConfig{maxWidth: 2, maxHeight: 1, mmapPath: "/tmp/nyx-test.shm", mmapSize: 8, useV2: true}
	ctx, cancel := context.WithCancel(context.Background())
	defer cancel()
	done := make(chan error, 1)
	go func() {
		done <- streamVideoLoop(ctx, client, output, cfg, policy)
	}()

	mkMMAPFrame := func(seq uint32) *pb.Image {
		return &pb.Image{
			Format: &pb.ImageFormat{
				Format:    pb.ImageFormat_RGBA8888,
				Width:     2,
				Height:    1,
				Transport: &pb.ImageTransport{Channel: pb.ImageTransport_MMAP},
			},
			Seq: seq,
		}
	}

	client.frames <- mkMMAPFrame(1)
	_ = output.waitLen(t, frameV2HeadSize)

	client.frames <- mkMMAPFrame(2)
	client.frames <- mkMMAPFrame(3)
	client.frames <- mkMMAPFrame(3)
	client.frames <- mkMMAPFrame(3)

	flushStart := time.Now()
	if err := policy.configureMode(modeActive, 60); err != nil {
		t.Fatal(err)
	}
	raw := output.waitLen(t, frameV2HeadSize*2)
	if elapsed := time.Since(flushStart); elapsed >= 100*time.Millisecond {
		t.Fatalf("expected pending frame to flush immediately on background -> active, took %v", elapsed)
	}
	seq, _, _, _, flags := decodeV2Header(t, raw[frameV2HeadSize:frameV2HeadSize*2])
	if seq != 3 || flags != frameFlagMMAP {
		t.Fatalf("expected pending MMAP frame seq 3, got seq=%d flags=%d", seq, flags)
	}

	cancel()
	if err := <-done; err != nil {
		t.Fatal(err)
	}
}

func TestMMAPGracefulFallbackToInlineStream(t *testing.T) {
	listener, err := net.Listen("tcp4", "127.0.0.1:0")
	if err != nil {
		t.Fatal(err)
	}
	srv := &mmapIntegrationServer{rejectMMAP: true}
	grpcServer := grpc.NewServer()
	pb.RegisterEmulatorControllerServer(grpcServer, srv)
	go func() { _ = grpcServer.Serve(listener) }()
	t.Cleanup(func() {
		grpcServer.Stop()
		_ = listener.Close()
	})

	mmapPath := filepath.Join(t.TempDir(), "fallback.shm")
	inputReader, inputWriter := io.Pipe()
	output := &byteWaitWriter{notify: make(chan struct{}, 16)}
	result := make(chan error, 1)
	port := listener.Addr().(*net.TCPAddr).Port
	go func() {
		result <- run([]string{"--port", strconv.Itoa(port), "--width", "2", "--height", "1", "--mmap", mmapPath}, inputReader, output)
	}()

	_, _ = io.WriteString(inputWriter, "tok\n")
	raw := output.waitLen(t, frameV2HeadSize+8)
	if binary.LittleEndian.Uint32(raw[0:4]) != frameV2Magic ||
		binary.LittleEndian.Uint32(raw[4:8]) != 11 ||
		binary.LittleEndian.Uint32(raw[20:24]) != 0 {
		t.Fatalf("unexpected fallback v2 header: %v", raw[:frameV2HeadSize])
	}
	if !bytes.Equal(raw[frameV2HeadSize:frameV2HeadSize+8], []byte{9, 8, 7, 6, 5, 4, 3, 2}) {
		t.Fatalf("unexpected fallback pixels: %v", raw[frameV2HeadSize:frameV2HeadSize+8])
	}
	if srv.streamCalls.Load() != 2 {
		t.Fatalf("expected 1 failed MMAP + 1 inline fallback call, got %d", srv.streamCalls.Load())
	}

	_, _ = io.WriteString(inputWriter, `{"type":"quit"}`+"\n")
	_ = inputWriter.Close()
	select {
	case err := <-result:
		if err != nil {
			t.Fatal(err)
		}
	case <-time.After(5 * time.Second):
		t.Fatal("timed out waiting for shutdown")
	}
}

func TestRunLoopbackIntegration(t *testing.T) {
	listener, err := net.Listen("tcp4", "127.0.0.1:0")
	if err != nil {
		t.Fatal(err)
	}
	server := grpc.NewServer()
	pb.RegisterEmulatorControllerServer(server, &integrationServer{})
	go func() { _ = server.Serve(listener) }()
	t.Cleanup(func() {
		server.Stop()
		_ = listener.Close()
	})

	inputReader, inputWriter := io.Pipe()
	output := &signalingWriter{wrote: make(chan struct{})}
	result := make(chan error, 1)
	port := listener.Addr().(*net.TCPAddr).Port
	go func() {
		result <- run([]string{"--port", strconv.Itoa(port), "--width", "2", "--height", "1"}, inputReader, output)
	}()
	if _, err := io.WriteString(inputWriter, "integration-token\n"); err != nil {
		t.Fatal(err)
	}
	select {
	case <-output.wrote:
	case <-time.After(5 * time.Second):
		t.Fatal("timed out waiting for frame")
	}
	if _, err := io.WriteString(inputWriter, "{\"type\":\"quit\"}\n"); err != nil {
		t.Fatal(err)
	}
	_ = inputWriter.Close()
	select {
	case err := <-result:
		if err != nil {
			t.Fatal(err)
		}
	case <-time.After(5 * time.Second):
		t.Fatal("timed out waiting for clean shutdown")
	}
	got := output.Bytes()
	want := append([]byte{2, 0, 0, 0, 1, 0, 0, 0}, []byte{1, 2, 3, 4, 5, 6, 7, 8}...)
	if !bytes.Equal(got, want) {
		t.Fatalf("unexpected wire frame: %v", got)
	}
}
