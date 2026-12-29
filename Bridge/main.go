package main

import (
	"bufio"
	"context"
	"encoding/binary"
	"encoding/json"
	"errors"
	"flag"
	"fmt"
	"io"
	"math"
	"net"
	"os"
	"os/signal"
	"path/filepath"
	"strings"
	"sync"
	"syscall"
	"time"

	pb "nyx-android-bridge/internal/emulatorpb"

	"google.golang.org/grpc"
	"google.golang.org/grpc/codes"
	"google.golang.org/grpc/credentials/insecure"
	"google.golang.org/grpc/status"
	"google.golang.org/protobuf/types/known/emptypb"
)

const (
	defaultWidth   = 1920
	defaultHeight  = 1080
	maxDimension   = 8192
	maxCommandSize = 1 << 20
	maxTokenSize   = 16 << 10

	// V2 binary framing used when --mmap is configured:
	// [0..4]   magic  "NYX2" (0x4E595832 LE)
	// [4..8]   seq    uint32 LE
	// [8..12]  width  uint32 LE
	// [12..16] height uint32 LE
	// [16..20] stride uint32 LE (width * 4)
	// [20..24] flags  uint32 LE (bit 0 = MMAP, bits 1–2 = skin rotation in quarter turns)
	frameV2Magic    uint32 = 0x4E595832
	frameFlagMMAP   uint32 = 1 << 0
	frameV2HeadSize        = 24
)

var (
	errEmptyFrame = errors.New("empty screenshot frame")
	errStreamEOF  = errors.New("screenshot stream EOF")
)

type videoMode int

const (
	modeActive videoMode = iota
	modeBackground
	modePaused
)

type touchItem struct {
	ID   int32 `json:"id"`
	X    int32 `json:"x"`
	Y    int32 `json:"y"`
	Down bool  `json:"down"`
}

type command struct {
	Type    string      `json:"type"`
	ID      int32       `json:"id"`
	X       int32       `json:"x"`
	Y       int32       `json:"y"`
	Down    bool        `json:"down"`
	Touches []touchItem `json:"touches,omitempty"`
	Key     string      `json:"key"`
	Action  string      `json:"action"`
	Text    string      `json:"text"`
	DY      int32       `json:"dy"`
	Active  *bool       `json:"active,omitempty"`
	Mode    string      `json:"mode,omitempty"`
	FPS     int         `json:"fps,omitempty"`
}

type framePolicy struct {
	mu            sync.Mutex
	mode          videoMode
	foregroundFPS int
	backgroundFPS int
	lastFrame     time.Time
	changed       chan struct{}
	cancelMode    context.CancelFunc
}

func newFramePolicy(fps int) *framePolicy {
	return &framePolicy{
		mode:          modeActive,
		foregroundFPS: fps,
		backgroundFPS: 5,
		changed:       make(chan struct{}, 1),
	}
}

func (p *framePolicy) beginPhase(parent context.Context) (videoMode, int, context.Context, context.CancelFunc) {
	p.mu.Lock()
	defer p.mu.Unlock()
	if p.mode == modePaused {
		p.cancelMode = nil
		return modePaused, p.backgroundFPS, nil, nil
	}
	phaseCtx, cancel := context.WithCancel(parent)
	p.cancelMode = cancel
	if p.mode == modeActive {
		return modeActive, p.foregroundFPS, phaseCtx, cancel
	}
	return modeBackground, p.backgroundFPS, phaseCtx, cancel
}

func (p *framePolicy) endPhase(cancel context.CancelFunc) {
	p.mu.Lock()
	p.cancelMode = nil
	p.mu.Unlock()
	if cancel != nil {
		cancel()
	}
}

func (p *framePolicy) configureMode(next videoMode, fps int) error {
	if fps != 0 && (fps < 1 || fps > 120) {
		return errors.New("video fps must be between 1 and 120")
	}
	p.mu.Lock()
	modeChanged := p.mode != next
	p.mode = next
	if fps != 0 {
		p.foregroundFPS = fps
	}
	p.lastFrame = time.Time{}
	cancel := p.cancelMode
	p.mu.Unlock()

	if modeChanged && cancel != nil {
		cancel()
	}
	select {
	case p.changed <- struct{}{}:
	default:
	}
	return nil
}

func (p *framePolicy) configure(active bool, fps int) error {
	next := modeBackground
	if active {
		next = modeActive
	}
	return p.configureMode(next, fps)
}

func (p *framePolicy) canEmit(now time.Time) bool {
	p.mu.Lock()
	defer p.mu.Unlock()
	if p.mode == modePaused {
		return false
	}
	fps := p.backgroundFPS
	if p.mode == modeActive {
		fps = p.foregroundFPS
	}
	if p.lastFrame.IsZero() {
		return true
	}
	// lastFrame tracks the VSync schedule, not the arrival time of a late packet.
	interval := time.Second / time.Duration(fps)
	return now.Sub(p.lastFrame) >= interval-interval/3
}

func (p *framePolicy) delay(now time.Time) time.Duration {
	p.mu.Lock()
	defer p.mu.Unlock()
	if p.mode == modePaused {
		return time.Hour
	}
	fps := p.backgroundFPS
	if p.mode == modeActive {
		fps = p.foregroundFPS
	}
	if p.lastFrame.IsZero() {
		return 0
	}
	remaining := time.Second/time.Duration(fps) - now.Sub(p.lastFrame)
	if remaining < 0 {
		return 0
	}
	return remaining
}

func (p *framePolicy) markFrame(now time.Time) {
	p.mu.Lock()
	defer p.mu.Unlock()
	if p.mode == modeActive && !p.lastFrame.IsZero() {
		interval := time.Second / time.Duration(p.foregroundFPS)
		next := p.lastFrame.Add(interval)
		// Rebase after a stall instead of banking a burst of catch-up frames.
		if now.Sub(next) < interval {
			p.lastFrame = next
			return
		}
	}
	p.lastFrame = now
}

type rpcClient interface {
	SendTouch(context.Context, *pb.TouchEvent, ...grpc.CallOption) (*emptypb.Empty, error)
	SendKey(context.Context, *pb.KeyboardEvent, ...grpc.CallOption) (*emptypb.Empty, error)
	InjectWheel(context.Context, ...grpc.CallOption) (grpc.ClientStreamingClient[pb.WheelEvent, emptypb.Empty], error)
	SetClipboard(context.Context, *pb.ClipData, ...grpc.CallOption) (*emptypb.Empty, error)
	GetClipboard(context.Context, *emptypb.Empty, ...grpc.CallOption) (*pb.ClipData, error)
}

type videoClient interface {
	GetScreenshot(context.Context, *pb.ImageFormat, ...grpc.CallOption) (*pb.Image, error)
	StreamScreenshot(context.Context, *pb.ImageFormat, ...grpc.CallOption) (grpc.ServerStreamingClient[pb.Image], error)
}

type bearerToken struct{ value string }

func (b bearerToken) GetRequestMetadata(context.Context, ...string) (map[string]string, error) {
	return map[string]string{"authorization": "Bearer " + b.value}, nil
}

func (bearerToken) RequireTransportSecurity() bool { return false }

func main() {
	if err := run(os.Args[1:], os.Stdin, os.Stdout); err != nil {
		fmt.Fprintln(os.Stderr, "bridge:", sanitizeError(err))
		os.Exit(1)
	}
}

type streamConfig struct {
	maxWidth  uint32
	maxHeight uint32
	mmapPath  string
	mmapSize  uint64
	useV2     bool
}

func prepareMMAPFile(path string, size uint64) (*os.File, string, error) {
	if !filepath.IsAbs(path) {
		return nil, "", errors.New("--mmap must be an absolute path")
	}
	clean := filepath.Clean(path)
	if size == 0 || size > math.MaxInt64 {
		return nil, "", errors.New("invalid mmap buffer size")
	}
	file, err := os.OpenFile(clean, os.O_RDWR|os.O_CREATE|os.O_EXCL|syscall.O_NOFOLLOW, 0o600)
	if err != nil {
		return nil, "", errors.New("cannot create private mmap frame file")
	}
	if err := file.Chmod(0o600); err != nil {
		_ = file.Close()
		_ = os.Remove(clean)
		return nil, "", errors.New("cannot secure mmap frame file")
	}
	if err := file.Truncate(int64(size)); err != nil {
		_ = file.Close()
		_ = os.Remove(clean)
		return nil, "", errors.New("cannot size mmap frame file")
	}
	return file, clean, nil
}

func run(args []string, stdin io.Reader, stdout io.Writer) error {
	flags := flag.NewFlagSet("nyx-android-bridge", flag.ContinueOnError)
	flags.SetOutput(io.Discard)
	port := flags.Int("port", 0, "emulator gRPC port")
	copySelection := flags.Bool("copy-selection", false, "copy a fresh Android selection to stdout and exit")
	width := flags.Uint("width", defaultWidth, "maximum frame width")
	height := flags.Uint("height", defaultHeight, "maximum frame height")
	fps := flags.Int("fps", 60, "maximum foreground frames per second")
	mmapFlag := flags.String("mmap", "", "private shared-memory file path for zero-copy frames")
	if err := flags.Parse(args); err != nil {
		return errors.New("invalid arguments")
	}
	if *port < 1 || *port > 65535 || flags.NArg() != 0 {
		return errors.New("--port must be between 1 and 65535")
	}
	if err := validateDimensions(*width, *height); err != nil {
		return err
	}
	if *fps < 1 || *fps > 120 {
		return errors.New("--fps must be between 1 and 120")
	}

	scanner := bufio.NewScanner(stdin)
	scanner.Buffer(make([]byte, 1024), maxCommandSize)
	if !scanner.Scan() {
		return errors.New("missing token on stdin")
	}
	token := strings.TrimSpace(scanner.Text())
	if token == "" || len(token) > maxTokenSize || strings.ContainsAny(token, "\r\n") {
		return errors.New("invalid token on stdin")
	}

	cfg := streamConfig{
		maxWidth:  uint32(*width),
		maxHeight: uint32(*height),
	}
	if *mmapFlag != "" {
		bufSize := uint64(*width) * uint64(*height) * 4
		file, cleanPath, err := prepareMMAPFile(*mmapFlag, bufSize)
		if err != nil {
			return err
		}
		defer func() {
			_ = file.Close()
			_ = os.Remove(cleanPath)
		}()
		cfg.mmapPath = cleanPath
		cfg.mmapSize = bufSize
		cfg.useV2 = true
	}

	ctx, stop := signal.NotifyContext(context.Background(), os.Interrupt, syscall.SIGTERM)
	defer stop()
	target := net.JoinHostPort("127.0.0.1", fmt.Sprint(*port))
	maxFrameBytes := int(*width)*int(*height)*4 + 64*1024
	conn, err := grpc.NewClient(target,
		grpc.WithTransportCredentials(insecure.NewCredentials()),
		grpc.WithPerRPCCredentials(bearerToken{value: token}),
		grpc.WithDefaultCallOptions(grpc.MaxCallRecvMsgSize(maxFrameBytes)),
	)
	if err != nil {
		return errors.New("cannot initialize local gRPC client")
	}
	defer conn.Close()
	client := pb.NewEmulatorControllerClient(conn)
	if *copySelection {
		return copyToHost(ctx, client, stdout)
	}

	ctx, cancel := context.WithCancel(ctx)
	defer cancel()
	policy := newFramePolicy(*fps)
	inputErr := make(chan error, 1)
	go func() {
		inputErr <- processCommands(ctx, scanner, client, policy)
		cancel()
	}()

	err = streamVideoLoop(ctx, client, stdout, cfg, policy)
	if err != nil && ctx.Err() == nil {
		return err
	}
	if ctx.Err() != nil {
		select {
		case inputFailure := <-inputErr:
			if inputFailure != nil && !errors.Is(inputFailure, context.Canceled) {
				return inputFailure
			}
		default:
		}
	}
	return nil
}

func streamVideoLoop(ctx context.Context, client videoClient, stdout io.Writer, cfg streamConfig, policy *framePolicy) error {
	writer := bufio.NewWriterSize(stdout, 64*1024)
	useMMAP := cfg.mmapPath != ""
	var localSeq uint32

	for ctx.Err() == nil {
		mode, phaseFPS, modeCtx, modeCancel := policy.beginPhase(ctx)
		switch mode {
		case modePaused:
			select {
			case <-ctx.Done():
				return nil
			case <-policy.changed:
			}

		case modeBackground:
			err := pollBackgroundScreenshots(modeCtx, client, writer, cfg, phaseFPS, &localSeq)
			interrupted := modeCtx.Err() != nil // endPhase itself cancels the context.
			policy.endPhase(modeCancel)
			if err != nil && !interrupted {
				return err
			}

		case modeActive:
			fellBack, err := runActiveStream(modeCtx, client, writer, cfg, policy, useMMAP, &localSeq)
			interrupted := modeCtx.Err() != nil
			policy.endPhase(modeCancel)
			if fellBack {
				useMMAP = false
				continue
			}
			if errors.Is(err, errStreamEOF) {
				return nil
			}
			if err != nil && !interrupted {
				return err
			}
		}
	}
	return nil
}

func runActiveStream(
	ctx context.Context,
	client videoClient,
	writer *bufio.Writer,
	cfg streamConfig,
	policy *framePolicy,
	tryMMAP bool,
	localSeq *uint32,
) (fallbackToInline bool, err error) {
	req := &pb.ImageFormat{
		Format: pb.ImageFormat_RGBA8888,
		Width:  cfg.maxWidth,
		Height: cfg.maxHeight,
	}
	if tryMMAP && cfg.mmapPath != "" {
		req.Transport = &pb.ImageTransport{
			Channel: pb.ImageTransport_MMAP,
			Handle:  "file://" + cfg.mmapPath,
		}
	}
	stream, err := client.StreamScreenshot(ctx, req)
	if err != nil {
		if ctx.Err() != nil {
			return false, nil
		}
		if tryMMAP {
			return true, nil
		}
		return false, errors.New("cannot start screenshot stream")
	}

	receivedAny := false
	for {
		image, receiveErr := stream.Recv()
		if receiveErr != nil {
			if ctx.Err() != nil {
				return false, nil
			}
			if tryMMAP && !receivedAny {
				// Emulator rejected or closed MMAP before delivering any frame; gracefully fall back to inline gRPC.
				return true, nil
			}
			if errors.Is(receiveErr, io.EOF) {
				return false, errStreamEOF
			}
			return false, errors.New("screenshot stream ended unexpectedly")
		}
		now := time.Now()
		if !policy.canEmit(now) {
			continue
		}
		if err := emitFrame(writer, image, cfg, tryMMAP, localSeq); err != nil {
			if errors.Is(err, errEmptyFrame) {
				continue
			}
			return false, err
		}
		policy.markFrame(now)
		receivedAny = true
		if err := writer.Flush(); err != nil {
			return false, errors.New("cannot write frame")
		}
	}
}

func pollBackgroundScreenshots(
	ctx context.Context,
	client videoClient,
	writer *bufio.Writer,
	cfg streamConfig,
	fps int,
	localSeq *uint32,
) error {
	if fps < 1 {
		fps = 5
	}
	interval := time.Second / time.Duration(fps)
	ticker := time.NewTicker(interval)
	defer ticker.Stop()

	req := &pb.ImageFormat{
		Format: pb.ImageFormat_RGBA8888,
		Width:  cfg.maxWidth,
		Height: cfg.maxHeight,
	}

	fetchOnce := func() error {
		callCtx, cancel := context.WithTimeout(ctx, 2*time.Second)
		defer cancel()
		image, err := client.GetScreenshot(callCtx, req)
		if err != nil {
			if ctx.Err() != nil {
				return nil
			}
			code := status.Code(err)
			if code == codes.FailedPrecondition || code == codes.DeadlineExceeded || code == codes.Canceled {
				return nil
			}
			return errors.New("background screenshot request failed")
		}
		if err := emitFrame(writer, image, cfg, false, localSeq); err != nil {
			if errors.Is(err, errEmptyFrame) {
				return nil
			}
			return err
		}
		if err := writer.Flush(); err != nil {
			return errors.New("cannot write frame")
		}
		return nil
	}

	if err := fetchOnce(); err != nil {
		return err
	}
	for {
		select {
		case <-ctx.Done():
			return nil
		case <-ticker.C:
			if err := fetchOnce(); err != nil {
				return err
			}
		}
	}
}

func extractDimensions(image *pb.Image) (uint32, uint32) {
	width, height := image.GetWidth(), image.GetHeight()
	if image.GetFormat() != nil {
		if image.GetFormat().GetWidth() != 0 {
			width = image.GetFormat().GetWidth()
		}
		if image.GetFormat().GetHeight() != 0 {
			height = image.GetFormat().GetHeight()
		}
	}
	return width, height
}

func emitFrame(writer io.Writer, image *pb.Image, cfg streamConfig, allowMMAP bool, localSeq *uint32) error {
	if !cfg.useV2 {
		return writeFrame(writer, image, cfg.maxWidth, cfg.maxHeight)
	}
	width, height := extractDimensions(image)
	payload := image.GetImage()
	if width == 0 || height == 0 {
		return errEmptyFrame
	}
	fitsRequested := width <= cfg.maxWidth && height <= cfg.maxHeight
	fitsRotated := width <= cfg.maxHeight && height <= cfg.maxWidth
	if !fitsRequested && !fitsRotated {
		return errors.New("invalid frame dimensions")
	}
	expected := uint64(width) * uint64(height) * 4
	if expected > uint64(math.MaxInt) {
		return errors.New("invalid RGBA frame size")
	}

	var flags uint32
	if len(payload) == 0 {
		// In MMAP mode, an empty image payload with valid dimensions signals pixels were written to the shm file.
		// Verify the emulator actually acknowledged MMAP transport (or did not return an inactive display frame).
		if !allowMMAP {
			return errEmptyFrame
		}
		transport := image.GetFormat().GetTransport()
		if transport != nil && transport.GetChannel() != pb.ImageTransport_MMAP {
			return errEmptyFrame
		}
		if expected > cfg.mmapSize {
			return errors.New("mmap frame exceeds buffer size")
		}
		flags = frameFlagMMAP
	} else if uint64(len(payload)) != expected {
		return errors.New("invalid RGBA frame size")
	}

	seq := image.GetSeq()
	if seq == 0 {
		*localSeq++
		seq = *localSeq
	} else {
		*localSeq = seq
	}

	var header [frameV2HeadSize]byte
	binary.LittleEndian.PutUint32(header[0:4], frameV2Magic)
	binary.LittleEndian.PutUint32(header[4:8], seq)
	binary.LittleEndian.PutUint32(header[8:12], width)
	binary.LittleEndian.PutUint32(header[12:16], height)
	binary.LittleEndian.PutUint32(header[16:20], width*4)
	// Touch injection uses the unrotated panel, not the screenshot orientation.
	flags |= (uint32(image.GetFormat().GetRotation().GetRotation()) & 3) << 1
	binary.LittleEndian.PutUint32(header[20:24], flags)
	if _, err := writer.Write(header[:]); err != nil {
		return errors.New("cannot write frame header")
	}
	if flags&frameFlagMMAP == 0 {
		if _, err := writer.Write(payload); err != nil {
			return errors.New("cannot write frame pixels")
		}
	}
	return nil
}

func validateDimensions(width, height uint) error {
	if width == 0 || height == 0 || width > maxDimension || height > maxDimension {
		return fmt.Errorf("--width and --height must be between 1 and %d", maxDimension)
	}
	if width > math.MaxInt/(height*4) {
		return errors.New("frame dimensions are too large")
	}
	return nil
}

// Never replace the Mac pasteboard with stale Android text if Ctrl+C had no effect.
// A separate, short-lived command keeps clipboard data out of video and diagnostics.
func copyToHost(parent context.Context, client rpcClient, out io.Writer) error {
	ctx, cancel := context.WithTimeout(parent, time.Second)
	defer cancel()
	before, err := client.GetClipboard(ctx, &emptypb.Empty{})
	if err != nil || sendCtrlCombo(ctx, client, "c") != nil {
		return errors.New("cannot copy selection")
	}
	ticker := time.NewTicker(25 * time.Millisecond)
	defer ticker.Stop()
	for {
		select {
		case <-ctx.Done():
			return errors.New("no clipboard update")
		case <-ticker.C:
			clip, err := client.GetClipboard(ctx, &emptypb.Empty{})
			if err != nil || len(clip.GetText()) > 16384 {
				return errors.New("cannot read selection")
			}
			if text := clip.GetText(); text != "" && text != before.GetText() {
				_, err = io.WriteString(out, text)
				return err
			}
		}
	}
}

func processCommands(ctx context.Context, scanner *bufio.Scanner, client rpcClient, policy *framePolicy) error {
	var nextPaste time.Time
	for scanner.Scan() {
		var cmd command
		if err := json.Unmarshal(scanner.Bytes(), &cmd); err != nil {
			return errors.New("invalid command JSON")
		}
		if cmd.Type == "quit" {
			return nil
		}
		if cmd.Type == "video" {
			if policy == nil {
				return errors.New("invalid video command")
			}
			if cmd.Mode != "" {
				var next videoMode
				switch cmd.Mode {
				case "active":
					next = modeActive
				case "background":
					next = modeBackground
				case "paused":
					next = modePaused
				default:
					return errors.New("invalid video mode")
				}
				if err := policy.configureMode(next, cmd.FPS); err != nil {
					return err
				}
				continue
			}
			if cmd.Active == nil {
				return errors.New("invalid video command")
			}
			if err := policy.configure(*cmd.Active, cmd.FPS); err != nil {
				return err
			}
			continue
		}
		// Android consumes Ctrl+V asynchronously. On a fresh API 37 guest,
		// Settings can still read the next clip 75 ms after the shortcut.
		// Delay only a following clipboard write, not an isolated paste.
		if cmd.Type == "paste" {
			if delay := time.Until(nextPaste); delay > 0 {
				select {
				case <-ctx.Done():
					return ctx.Err()
				case <-time.After(delay):
				}
			}
		}
		if err := dispatchCommand(ctx, client, cmd); err != nil {
			return err
		}
		if cmd.Type == "paste" {
			nextPaste = time.Now().Add(200 * time.Millisecond)
		}
	}
	if err := scanner.Err(); err != nil {
		return errors.New("command input is too large or unreadable")
	}
	return nil
}

func dispatchCommand(ctx context.Context, client rpcClient, cmd command) error {
	callCtx, cancel := context.WithTimeout(ctx, 5*time.Second)
	defer cancel()
	switch cmd.Type {
	case "touch":
		var touches []*pb.Touch
		if len(cmd.Touches) > 0 {
			if len(cmd.Touches) > 10 {
				return errors.New("too many touch points")
			}
			touches = make([]*pb.Touch, 0, len(cmd.Touches))
			for _, item := range cmd.Touches {
				if item.ID < 0 || item.ID > 9 {
					return errors.New("invalid touch identifier")
				}
				pressure := int32(0)
				if item.Down {
					pressure = 1024
				}
				touches = append(touches, &pb.Touch{X: item.X, Y: item.Y, Identifier: item.ID, Pressure: pressure})
			}
		} else {
			if cmd.ID < 0 || cmd.ID > 9 {
				return errors.New("invalid touch identifier")
			}
			pressure := int32(0)
			if cmd.Down {
				pressure = 1024
			}
			touches = []*pb.Touch{{X: cmd.X, Y: cmd.Y, Identifier: cmd.ID, Pressure: pressure}}
		}
		_, err := client.SendTouch(callCtx, &pb.TouchEvent{Touches: touches})
		if err != nil {
			return errors.New("touch command failed")
		}
	case "key":
		eventType, ok := map[string]pb.KeyboardEvent_KeyEventType{
			"down":  pb.KeyboardEvent_keydown,
			"up":    pb.KeyboardEvent_keyup,
			"press": pb.KeyboardEvent_keypress,
		}[cmd.Action]
		if !ok || cmd.Key == "" || len(cmd.Key) > 128 {
			return errors.New("invalid key command")
		}
		_, err := client.SendKey(callCtx, &pb.KeyboardEvent{EventType: eventType, Key: normalizeKey(cmd.Key)})
		if err != nil {
			return errors.New("key command failed")
		}
	case "text":
		if cmd.Text == "" || len(cmd.Text) > 4096 || !isSupportedText(cmd.Text) {
			return errors.New("invalid text command")
		}
		_, err := client.SendKey(callCtx, &pb.KeyboardEvent{EventType: pb.KeyboardEvent_keypress, Text: cmd.Text})
		if err != nil {
			return errors.New("text command failed")
		}
	case "paste":
		if cmd.Text == "" || len(cmd.Text) > 16384 {
			return errors.New("invalid paste command")
		}
		if _, err := client.SetClipboard(callCtx, &pb.ClipData{Text: cmd.Text}); err != nil {
			return errors.New("clipboard paste failed")
		}
		// setClipboard schedules work on the emulator looper. Allow the guest
		// clipboard service to receive it before delivering the shortcut.
		select {
		case <-callCtx.Done():
			return callCtx.Err()
		case <-time.After(25 * time.Millisecond):
		}
		if err := sendCtrlCombo(callCtx, client, "v"); err != nil {
			return errors.New("paste key failed")
		}
	case "copy":
		if err := sendCtrlCombo(callCtx, client, "c"); err != nil {
			return errors.New("copy key failed")
		}
	case "wheel":
		wheel, err := client.InjectWheel(callCtx)
		if err == nil {
			err = wheel.Send(&pb.WheelEvent{Dy: cmd.DY})
		}
		if err == nil {
			_, err = wheel.CloseAndRecv()
		}
		if err != nil {
			return errors.New("wheel command failed")
		}
	default:
		return errors.New("unknown command type")
	}
	return nil
}

func sendCtrlCombo(ctx context.Context, client rpcClient, key string) error {
	if _, err := client.SendKey(ctx, &pb.KeyboardEvent{EventType: pb.KeyboardEvent_keydown, Key: "Control"}); err != nil {
		return err
	}
	_, pressErr := client.SendKey(ctx, &pb.KeyboardEvent{EventType: pb.KeyboardEvent_keypress, Key: key})
	_, upErr := client.SendKey(ctx, &pb.KeyboardEvent{EventType: pb.KeyboardEvent_keyup, Key: "Control"})
	if pressErr != nil {
		return pressErr
	}
	return upErr
}

func isSupportedText(value string) bool {
	for _, character := range value {
		if character == '\n' || character == '\t' || (character >= 0x20 && character < 0x7f) {
			continue
		}
		return false
	}
	return true
}

func normalizeKey(key string) string {
	switch key {
	case "Home":
		return "GoHome"
	case "Back":
		return "GoBack"
	default:
		return key
	}
}

func writeFrame(writer io.Writer, image *pb.Image, maxWidth, maxHeight uint32) error {
	if len(image.GetImage()) == 0 {
		return errEmptyFrame
	}
	width, height := extractDimensions(image)
	fitsRequestedOrientation := width <= maxWidth && height <= maxHeight
	fitsRotatedOrientation := width <= maxHeight && height <= maxWidth
	if width == 0 || height == 0 || (!fitsRequestedOrientation && !fitsRotatedOrientation) {
		return errors.New("invalid frame dimensions")
	}
	expected := uint64(width) * uint64(height) * 4
	if expected > uint64(math.MaxInt) || uint64(len(image.GetImage())) != expected {
		return errors.New("invalid RGBA frame size")
	}
	var header [8]byte
	binary.LittleEndian.PutUint32(header[0:4], width)
	binary.LittleEndian.PutUint32(header[4:8], height)
	if _, err := writer.Write(header[:]); err != nil {
		return errors.New("cannot write frame header")
	}
	if _, err := writer.Write(image.GetImage()); err != nil {
		return errors.New("cannot write frame pixels")
	}
	return nil
}

func sanitizeError(err error) string {
	if err == nil {
		return "unknown error"
	}
	return err.Error()
}
