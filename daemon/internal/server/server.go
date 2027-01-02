// Package server exposes the daemon over a token-protected local HTTP API.
package server

import (
	"context"
	"crypto/subtle"
	"database/sql"
	"encoding/json"
	"errors"
	"net/http"
	"os"
	"os/exec"
	"path"
	"path/filepath"
	"runtime"
	"strconv"
	"strings"
	"sync"
	"time"

	"github.com/walkerkiller/coursive/daemon/internal/agent"
	"github.com/walkerkiller/coursive/daemon/internal/asr"
	canvaspkg "github.com/walkerkiller/coursive/daemon/internal/canvas"
	coursepkg "github.com/walkerkiller/coursive/daemon/internal/courses"
	"github.com/walkerkiller/coursive/daemon/internal/datasync"
	"github.com/walkerkiller/coursive/daemon/internal/dl"
	"github.com/walkerkiller/coursive/daemon/internal/events"
	"github.com/walkerkiller/coursive/daemon/internal/jobs"
	"github.com/walkerkiller/coursive/daemon/internal/library"
	"github.com/walkerkiller/coursive/daemon/internal/lms"
	"github.com/walkerkiller/coursive/daemon/internal/mineru"
	"github.com/walkerkiller/coursive/daemon/internal/notion"
	"github.com/walkerkiller/coursive/daemon/internal/pluginbridge"
	"github.com/walkerkiller/coursive/daemon/internal/pluginfabric"
	"github.com/walkerkiller/coursive/daemon/internal/sources"
	"github.com/walkerkiller/coursive/daemon/internal/store"
)

// Version is set at release builds with -ldflags "-X github.com/walkerkiller/coursive/daemon/internal/server.Version=…".
var Version = "0.1.0"

type Server struct {
	// Production servers use only the generated Spec 0052 policy. A separate
	// fixture can exercise proposed additions without changing that policy.
	draftDeskTools map[string]deskPolicy
	Launch         func(func())
	Speech         pluginfabric.Speech
	// Returns currently enabled and granted local OCR bindings.
	DocumentParsers func(context.Context) []pluginfabric.LocalDocumentParser
	Token           string
	// HostKey is private to the supervised assistant process; see hostOnly.
	HostKey        string
	ScheduledToken string
	// Sources runs the installed source plugins.
	Sources *sources.Registry
	// Market lists source plugins from the plugin index and installs them.
	Market            *sources.Market
	St                *store.Store
	Lib               *library.Library
	Jobs              *jobs.Manager
	Eng               *dl.Engine
	Bus               *events.Bus
	Agent             agent.AgentTransport
	EmbeddedHost      http.Handler
	studyMediaWorkers sync.WaitGroup
	// Runtime installs Node.js and the agent's dependencies.
	Runtime *agent.EnvManager
	// Ctx lives as long as the daemon; background work started by a request uses it.
	Ctx context.Context
	// MinerU parses uploaded courseware.
	MinerU *mineru.Service
	// Local installs and runs on-device speech recognition models.
	Local *asr.LocalManager
	// Notes is the in-app notification feed.
	Notes *events.Feed
	// LMS keeps learning-platform data from sources that announce lms.
	LMS *lms.Service
	// Notion syncs notes and transcripts into a Notion workspace.
	Notion *notion.Service
	// Data makes backups and syncs the library over WebDAV.
	Data *datasync.Service
	// PluginActions answers declarative UI actions. A nil bridge answers
	// "unavailable" (docs/specs/0032-ui-extension-protocol.md).
	PluginActions *pluginbridge.Bridge
	// PluginWebPages serves the resources of plugin Web UI pages; without it
	// every page falls back to its native surface.
	PluginWebPages WebUIPages
	// PluginWebPreview opens Web UI pages on a platform whose renderer has not
	// passed its security review yet (COURSIVE_WEBUI_PREVIEW=1, development only).
	PluginWebPreview bool

	DeskPairFile, DeskOrigin string
	desk                     deskSessions
	bridge                   appBridge
	views                    uiViews
	remote                   remoteCards
	work                     remoteWork
	commands                 uiCommands
	syncMu                   sync.Mutex
	courseDone               chan struct{}
	lastCourse               time.Time
	relayed                  relayCache
	slideHeaders             sync.Map // lecture id -> map[slide url]headers
	web                      webSessions
	watchOnceInit            sync.Once
	w                        *watchState

	obsidianMu      sync.Mutex
	obsidianTimer   *time.Timer
	obsidianRunning bool // an automatic export is in progress
	obsidianPending bool // notes changed during it; export again after
	notionTimer     *time.Timer
}

func (s *Server) Handler() http.Handler {
	if s.Agent == nil {
		s.Agent = &agent.Supervisor{}
	}
	mux := http.NewServeMux()
	h := func(pattern string, f func(http.ResponseWriter, *http.Request) (any, error)) {
		mux.HandleFunc(pattern, func(w http.ResponseWriter, r *http.Request) {
			v, err := f(w, r)
			if err != nil {
				writeErr(w, err)
				return
			}
			if s.Data != nil && r.Method != "GET" && pattern != "POST /api/canvases/{id}/layout" && pattern != "POST /api/desk/{kind}/{id}/focus/{view}/{action}" && pattern != "POST /api/courses/{id}/material-files/batches" && !strings.HasPrefix(r.URL.Path, "/api/sync") && !strings.HasPrefix(r.URL.Path, "/api/devices") && !strings.HasPrefix(r.URL.Path, "/api/data") && !strings.HasPrefix(r.URL.Path, "/api/ui/") {
				var dir string
				if pattern == "PUT /api/canvases/{id}/document" && s.Lib != nil && s.Lib.Native != nil {
					graph := s.Lib.Native.Snapshot()
					if board, ok := graph.Canvases[r.PathValue("id")]; ok {
						dir = board.Dir(graph.Spaces[board.SpaceID])
					}
				}
				s.Data.CanvasSaved(s.Ctx, dir)
			}
			if v != nil {
				writeJSON(w, http.StatusOK, v)
			}
		})
	}
	h("GET /api/health", s.health)
	h("POST /api/attachments", s.attach)
	h("DELETE /api/attachments/{id}", s.deleteAttachment)
	h("POST /api/attachments/{action}", s.attachment)
	h("GET /api/attachments/draft", s.attachment)
	h("POST /api/speech/speak", s.speak)
	h("GET /api/plugins/resolved", s.pluginCatalog)
	h("GET /api/profile", s.profile)
	h("PUT /api/profile", s.profile)
	h("GET /api/profile/avatar", s.profileAvatar)
	h("PUT /api/profile/avatar", s.profileAvatar)
	h("POST /api/desk/{kind}/{id}/focus/{view}/{action}", s.deskFocus)
	h("PUT /api/ui/views/{view}", s.reportView)
	h("GET /api/ui/snapshot", s.uiSnapshot)
	h("POST /api/ui/commands", s.commandView)
	h("POST /api/ui/commands/{id}/ack", s.reportCommand)
	h("POST /api/desk/{kind}/{id}/sessions", s.openDeskSession)
	h("DELETE /api/desk/{kind}/{id}/sessions/{task}", s.closeDeskSession)
	h("POST /api/desk/{kind}/{id}/drafts/{task}", s.submitDeskDraft)
	h("GET /api/desk/{kind}/{id}/folder-undo", s.folderUndoHistory)
	h("GET /api/desk/{kind}/{id}/drafts", s.deskDraftList)
	h("GET /api/desk/{kind}/{id}/drafts/{task}/material/{card}", s.previewDeskMaterial)
	h("GET /api/desk-bridge/material-citation", s.quizMaterialCitation)
	h("GET /api/desk/{kind}/{id}/drafts/{task}/sources/{anchor}", s.deskSourceLocation)
	h("POST /api/desk/{kind}/{id}/drafts/{task}/{action}", s.deskDecision)
	mux.HandleFunc("POST /api/plugin-actions", s.pluginAction)
	mux.HandleFunc("GET /api/plugin-actions/state", s.pluginViewState)
	mux.HandleFunc("GET /api/plugin-actions/proposals/{id}", s.pluginProposal)
	mux.HandleFunc("POST /api/plugin-actions/proposals/{id}/apply", s.pluginProposalApply)
	mux.HandleFunc("POST /api/plugin-actions/proposals/{id}/reject", s.pluginProposalReject)
	mux.HandleFunc("GET /api/plugin-web/admission", s.pluginWebAdmission)
	mux.HandleFunc("POST /api/plugin-web/sessions", s.pluginWebOpen)
	mux.HandleFunc("POST /api/plugin-web/sessions/{id}/navigate", s.pluginWebNavigate)
	mux.HandleFunc("POST /api/plugin-web/sessions/{id}/messages", s.pluginWebMessage)
	mux.HandleFunc("DELETE /api/plugin-web/sessions/{id}", s.pluginWebClose)
	s.sourceRoutes(h)
	h("GET /api/sources/links", s.linkProviders)
	h("POST /api/sources/links", s.importLink)
	mux.HandleFunc("GET /api/sources/links/stream", s.linkStream)
	s.lmsRoutes(h)

	h("GET /api/spaces", s.spaces)
	h("GET /api/links/resolve", s.resolveLink)
	mux.HandleFunc("GET /api/materials/{id}/file", s.materialFile)
	h("POST /api/spaces/{id}", s.spaces)
	h("GET /api/courses", s.courses)
	h("POST /api/local-courses", s.createLocalCourse)
	h("POST /api/courses/{id}/local-videos", s.importLocalVideo)
	h("PATCH /api/courses/{id}", s.patchCourse)
	h("GET /api/courses/{id}/lectures", s.lectures)
	h("GET /api/lectures/{id}", s.lecture)
	h("GET /api/lectures/{id}/media", s.media)
	h("POST /api/lectures/{id}/restore-video", s.restoreLecture)
	h("GET /api/video-recovery/{task}", s.recoveryStatus)
	h("DELETE /api/video-recovery/{task}", s.recoveryStatus)
	h("GET /api/lectures/{id}/slides", s.slides)
	h("GET /api/lectures/{id}/transcript", s.transcript)
	h("PUT /api/lectures/{id}/playback", s.playback)
	h("POST /api/lectures/{id}/bookmarks", s.addBookmark)
	h("DELETE /api/bookmarks/{id}", func(_ http.ResponseWriter, r *http.Request) (any, error) {
		id, _ := strconv.ParseInt(r.PathValue("id"), 10, 64)
		return ok(), s.St.DeleteBookmark(r.Context(), id)
	})
	h("GET /api/recent", func(_ http.ResponseWriter, r *http.Request) (any, error) { return s.St.RecentLectures(r.Context(), 20) })
	h("GET /api/recent/canvases", func(_ http.ResponseWriter, r *http.Request) (any, error) {
		return s.Lib.Boards.RecentCanvases(r.Context(), 20)
	})
	h("POST /api/recent/canvases/{kind}/{id}", func(_ http.ResponseWriter, r *http.Request) (any, error) {
		err := s.Lib.Boards.VisitCanvas(r.Context(), r.PathValue("kind"), r.PathValue("id"))
		if err == nil {
			s.Bus.Publish("canvas_opened", map[string]string{"kind": r.PathValue("kind"), "id": r.PathValue("id")})
		}
		return ok(), studyError(err)
	})

	h("GET /api/jobs", func(_ http.ResponseWriter, r *http.Request) (any, error) { return s.Jobs.List(r.Context()) })
	h("POST /api/jobs", s.enqueue)
	h("POST /api/jobs/clear", func(_ http.ResponseWriter, r *http.Request) (any, error) {
		var freed int64
		if r.URL.Query().Get("files") == "1" {
			done, err := s.St.Jobs(r.Context(), "done")
			if err != nil {
				return nil, err
			}
			for _, j := range done {
				n, err := s.Jobs.RemoveFiles(r.Context(), j.ID)
				if err != nil {
					return map[string]any{"ok": false, "freed": freed}, err
				}
				freed += n
			}
		}
		return map[string]any{"ok": true, "freed": freed}, s.St.ClearFinishedJobs(r.Context())
	})
	h("POST /api/jobs/bulk", func(_ http.ResponseWriter, r *http.Request) (any, error) {
		var in struct {
			Action string   `json:"action"`
			IDs    []string `json:"ids"`
		}
		if err := decode(r, &in); err != nil {
			return nil, err
		}
		if in.Action != "pause" && in.Action != "resume" && in.Action != "retry" && in.Action != "cancel" {
			return nil, badRequest("action 只能是 pause、resume、retry 或 cancel")
		}
		n, err := s.Jobs.Bulk(r.Context(), in.Action, in.IDs)
		return map[string]any{"changed": n}, err
	})
	h("POST /api/jobs/{id}/{action}", s.jobAction)
	h("DELETE /api/jobs/{id}", func(_ http.ResponseWriter, r *http.Request) (any, error) {
		if r.URL.Query().Get("files") == "1" {
			freed, err := s.Jobs.RemoveFiles(r.Context(), r.PathValue("id"))
			return map[string]any{"ok": err == nil, "freed": freed}, err
		}
		return ok(), s.Jobs.Remove(r.Context(), r.PathValue("id"))
	})
	h("GET /api/local", func(_ http.ResponseWriter, r *http.Request) (any, error) { return s.St.LocalItems(r.Context()) })
	h("DELETE /api/lectures/{id}/assets/{kind}", s.removeAsset)

	h("GET /api/search", func(_ http.ResponseWriter, r *http.Request) (any, error) {
		q := r.URL.Query()
		limit, _ := strconv.Atoi(q.Get("limit"))
		return s.St.Search(r.Context(), q.Get("q"), q.Get("course_id"), limit)
	})
	h("GET /api/notes", func(_ http.ResponseWriter, r *http.Request) (any, error) {
		q := r.URL.Query()
		return s.St.Notes(r.Context(), q.Get("course_id"), q.Get("lecture_id"))
	})
	h("GET /api/notes/{id}", func(_ http.ResponseWriter, r *http.Request) (any, error) {
		return s.St.Note(r.Context(), r.PathValue("id"))
	})
	h("PUT /api/notes", s.putNote)
	h("GET /api/canvases/{id}", func(_ http.ResponseWriter, r *http.Request) (any, error) {
		v, e := s.Lib.Boards.CanvasSummaryOf(r.Context(), r.PathValue("id"))
		return v, studyError(e)
	})
	h("POST /api/canvases/{id}/layout", func(_ http.ResponseWriter, r *http.Request) (any, error) {
		if _, _, e := s.Lib.Boards.ResolveCanvas(r.PathValue("id")); e != nil {
			return nil, studyError(e)
		}
		var req canvaspkg.LayoutRequest
		if e := decode(r, &req); e != nil {
			return nil, e
		}
		result, e := canvaspkg.SolveLayout(req)
		return result, studyError(e)
	})
	h("GET /api/canvases/{id}/drafts", s.canvasRequest(s.deskDraftList))
	h("GET /api/canvases/{id}/folder", s.canvasFolder)
	h("POST /api/canvases/{id}/folder", s.canvasFolder)
	h("PATCH /api/canvases/{id}/folder", s.canvasFolder)
	h("GET /api/canvases/{id}/folder/passage", s.materialPassage)
	h("GET /api/canvases/{id}/folder/file", s.canvasFolderFile)
	h("POST /api/canvases/{id}/folder/file", s.canvasFolderFile)
	h("POST /api/canvases/{id}/course-items", s.courseCanvasItems)
	h("POST /api/canvases/{id}/folder/place", s.placeFolderMaterial)
	h("POST /api/canvases/{id}/folder/parse", s.parseFolderPDF)
	s.registerStudyCanvasRoutes(h)
	h("GET /api/canvases", s.listCanvases)
	h("POST /api/canvases", s.createCanvas)
	h("PATCH /api/canvases/{id}", s.patchCanvas)
	h("DELETE /api/canvases/{id}", s.deleteCanvas)
	mux.HandleFunc("GET /api/canvases/{id}/bundle", s.canvasBundle)
	h("POST /api/canvases/import-bundle", s.importCanvasBundle)
	h("GET /api/canvases/{id}/reference", func(_ http.ResponseWriter, r *http.Request) (any, error) {
		if _, _, e := s.Lib.Boards.ResolveCanvas(r.PathValue("id")); e != nil {
			return nil, studyError(e)
		}
		p, e := s.Lib.Boards.PreviewPortal(r.Context(), r.URL.Query().Get("link"))
		return p, studyError(e)
	})
	h("POST /api/canvases/{id}/transfer", s.transferSelection)
	h("POST /api/canvases/{id}/fork-card", s.forkCard)
	h("GET /api/canvases/{id}/deleted", s.deletedCards)
	h("POST /api/canvases/{id}/deleted/{card}/restore", s.restoreDeletedCard)
	mux.Handle("POST /api/canvases/{id}/signals", s.Agent)
	mux.Handle("GET /api/canvases/{id}/signals/{receipt}", s.Agent)
	h("POST /api/canvases/{id}/workspace/{tool}", s.hostOnly(s.drawerTool))
	h("POST /api/canvases/{id}/workspace-quiz/undo", s.undoDrawerQuiz)
	h("GET /api/canvases/{id}/course-resources", s.drawerCourseResources)
	h("GET /api/canvases/{id}/folder/page", s.drawerMaterialPreview)
	h("GET /api/canvases/{id}/manifest", s.canvasManifest)
	h("GET /api/canvases/{id}/sessions", s.canvasSessions)
	h("PUT /api/canvases/{id}/sessions/{session}", s.hostOnly(s.canvasSessions))
	h("GET /api/canvases/{id}/memory", s.canvasMemory)
	h("PATCH /api/canvases/{id}/memory/cards/{card}", s.patchCardMemory)
	h("GET /api/unified-search", s.unifiedSearch)
	h("DELETE /api/notes/{id}", func(_ http.ResponseWriter, r *http.Request) (any, error) {
		err := s.Lib.Courses.DeleteNote(r.Context(), r.PathValue("id"))
		if err == nil {
			s.noteDeleted(r.PathValue("id"))
		}
		return ok(), err
	})

	h("GET /api/settings", func(_ http.ResponseWriter, r *http.Request) (any, error) { return s.St.Settings(r.Context()) })
	h("PUT /api/settings", s.putSettings)
	h("GET /api/locations/recordings", s.recordingLocation)
	h("PUT /api/locations/recordings", s.setRecordingLocation)
	h("GET /api/library", s.library)
	h("GET /api/library/catalog", func(_ http.ResponseWriter, r *http.Request) (any, error) {
		return s.Lib.Boards.CourseCatalog(r.Context(), r.URL.Query().Get("course_id"))
	})
	h("GET /api/lectures/{id}/transcript-review", s.transcriptReview)
	h("PUT /api/lectures/{id}/transcript-review", s.transcriptReview)
	h("PATCH /api/lectures/{id}/transcript-review", s.transcriptReview)
	h("GET /api/lectures/{id}/transcript-review/context", s.transcriptReviewContext)
	h("POST /api/library/reindex", func(_ http.ResponseWriter, r *http.Request) (any, error) {
		n, err := s.Lib.Courses.RepairAndReindex(r.Context())
		var pending *coursepkg.MirrorRepairPending
		if errors.As(err, &pending) {
			return nil, apiError{http.StatusConflict, pending.Error()}
		}
		if err == nil {
			s.Bus.Publish("library_changed", map[string]int{"indexed": n})
		}
		return map[string]int{"indexed": n}, err
	})
	h("POST /api/library/export", s.export)
	h("POST /api/library/obsidian", s.exportObsidian)
	h("GET /api/notion", s.notionStatus)
	h("PUT /api/notion", s.notionConfigure)
	h("POST /api/notion/connect", s.notionConnect)
	h("POST /api/notion/disconnect", s.notionDisconnect)
	h("GET /api/notion/pages", s.notionPages)
	h("POST /api/notion/sync", s.notionSync)
	h("GET /api/asr", func(http.ResponseWriter, *http.Request) (any, error) {
		cfg, chans, events := s.Jobs.ASR.Status()
		return map[string]any{"config": cfg, "channels": chans, "events": events}, nil
	})
	h("POST /api/asr/transcribe", s.transcribeVoice)
	h("GET /api/asr/local", s.localASRStatus)
	h("POST /api/asr/local/install", s.localASRInstall)
	h("POST /api/asr/local/cancel", func(http.ResponseWriter, *http.Request) (any, error) {
		s.Local.Cancel()
		return ok(), nil
	})
	h("DELETE /api/asr/local/models/{id}", s.localASRRemove)
	h("PUT /api/asr/local/location", s.localASRLocation)
	h("GET /api/watch", s.watchStatus)
	h("POST /api/watch/run", s.watchNow)
	h("GET /api/notifications", func(http.ResponseWriter, *http.Request) (any, error) {
		items, unread := s.Notes.List()
		return map[string]any{"items": items, "unread": unread}, nil
	})
	h("POST /api/notifications/read", func(_ http.ResponseWriter, r *http.Request) (any, error) {
		var in struct {
			IDs []string `json:"ids"`
			All bool     `json:"all"`
		}
		if err := decode(r, &in); err != nil {
			return nil, err
		}
		if in.All {
			in.IDs = nil
		} else if len(in.IDs) == 0 {
			return nil, badRequest("ids 或 all 必填")
		}
		s.Notes.MarkRead(in.IDs)
		_, unread := s.Notes.List()
		s.Bus.Publish("notifications_read", map[string]int{"unread": unread})
		return map[string]int{"unread": unread}, nil
	})
	h("GET /api/activity", s.activity)
	h("GET /api/activity/day", s.activityDay)
	h("POST /api/activity", s.addActivity)
	h("POST /api/agent/event", s.agentEvent)
	h("GET /api/agent/conversations", s.hostOnly(s.assistantHistory))
	h("GET /api/agent/conversations/{session}", s.hostOnly(s.assistantHistory))
	h("PUT /api/agent/conversations/{session}", s.hostOnly(s.assistantHistory))
	h("DELETE /api/agent/conversations/{session}", s.hostOnly(s.assistantHistory))
	h("PUT /api/agent/session-metadata/{session}", s.hostOnly(s.editAgentSession))
	h("DELETE /api/agent/session-metadata/{session}", s.hostOnly(s.editAgentSession))
	h("PUT /api/agent/task-index", s.hostOnly(s.publishAgentTaskIndex))
	h("GET /api/agent/runtime", func(_ http.ResponseWriter, r *http.Request) (any, error) { return s.Runtime.Status(r.Context()), nil })
	h("POST /api/agent/runtime/install", func(_ http.ResponseWriter, r *http.Request) (any, error) {
		var in struct {
			Mirror string `json:"mirror"`
		}
		if err := decode(r, &in); err != nil {
			return nil, err
		}
		if _, ok := agent.EnvMirrors[in.Mirror]; !ok {
			return nil, badRequest("mirror 只能是 npmmirror 或 official")
		}
		if err := s.Runtime.Start(s.Ctx, in.Mirror); errors.Is(err, agent.ErrEnvRunning) {
			return nil, apiError{http.StatusConflict, err.Error()}
		} else if err != nil {
			return nil, err
		}
		return s.Runtime.Status(r.Context()), nil
	})
	h("GET /api/quizzes", s.quizzes)
	h("POST /api/quizzes", s.addQuiz)
	h("GET /api/creation-operations/{kind}/{id}", s.creationOperationStatus)
	h("POST /api/creation-operations/{kind}/{id}", s.applyCreationOperation)
	h("GET /api/quizzes/{id}", s.quiz)
	h("DELETE /api/quizzes/{id}", s.deleteQuiz)
	h("POST /api/quizzes/{id}/attempts", s.addQuizAttempt)
	h("GET /api/schedule", s.schedule)
	h("GET /api/schedule/{id}", s.scheduleItem)
	h("POST /api/schedule", s.addSchedule)
	h("POST /api/schedule/import", s.importSchedule)
	h("PATCH /api/schedule/{id}", s.patchSchedule)
	h("PATCH /api/lms/items/{id}", func(_ http.ResponseWriter, r *http.Request) (any, error) {
		id := r.PathValue("id")
		if s.LMS == nil || !lms.IsItem(id) {
			return nil, badRequest("学习平台作业无效")
		}
		return s.patchLMSItem(r, id)
	})
	h("DELETE /api/schedule/{id}", s.deleteSchedule)
	h("POST /api/schedule/{id}/confirmed-delete", s.deleteConfirmedSchedule)

	h("GET /api/lectures/{id}/timeline", s.timeline)
	h("PUT /api/lectures/{id}/timeline", s.putTimeline)
	h("PUT /api/lectures/{id}/timeline/confirmed", s.putConfirmedTimeline)
	h("DELETE /api/lectures/{id}/timeline", s.deleteTimeline)
	h("GET /api/lectures/{id}/courseware", s.courseware)
	h("POST /api/lectures/{id}/courseware", s.uploadCourseware)
	h("DELETE /api/lectures/{id}/courseware", s.deleteCourseware)
	h("GET /api/lectures/{id}/courseware/text", s.coursewareText)
	h("GET /api/lectures/{id}/courseware/search", s.searchCourseware)
	h("GET /api/lectures/{id}/courseware/displayed-page", s.displayedCoursewarePage)
	h("GET /api/lectures/{id}/courseware/page-preview", s.classroomPagePreview)
	h("POST /api/courses/{id}/canvas-note", s.linkCourseNote)
	h("POST /api/courses/{id}/material-folder", s.courseFolder)
	h("GET /api/courses/{id}/local-materials", s.localMaterials)
	h("GET /api/courses/{id}/material-files", s.courseFiles)
	h("GET /api/courses/{id}/material-files/read", s.readCourseFile)
	h("POST /api/courses/{id}/material-files/batches", s.previewCourseFiles)
	h("GET /api/material-file-batches/{id}", s.courseFileBatchState)
	h("POST /api/material-file-batches/{id}/apply", s.applyCourseFiles)
	h("POST /api/material-file-batches/{id}/undo", s.undoCourseFiles)
	mux.HandleFunc("GET /api/lectures/{id}/slides/{idx}/image", s.slideImage)
	mux.HandleFunc("GET /api/lectures/{id}/streams/{n}", s.relayStream)
	mux.HandleFunc("GET /api/lectures/{id}/recording", s.recording)
	h("GET /api/storage", s.storage)
	h("POST /api/storage/clean", s.storageClean)
	mux.HandleFunc("GET /api/data/export", s.dataExport)
	h("GET /api/data/estimate", func(http.ResponseWriter, *http.Request) (any, error) { return s.Data.Estimate(), nil })
	h("POST /api/data/import", s.dataImport)
	h("GET /api/data/import/{id}", func(_ http.ResponseWriter, r *http.Request) (any, error) {
		pv, err := s.Data.Inspect(r.PathValue("id"))
		return pv, dataErr(err)
	})
	h("POST /api/data/import/{id}/apply", s.dataRestore)
	h("DELETE /api/data/import/{id}", func(_ http.ResponseWriter, r *http.Request) (any, error) {
		s.Data.Discard(r.PathValue("id"))
		return ok(), nil
	})
	h("GET /api/sync", func(http.ResponseWriter, *http.Request) (any, error) { return s.Data.Status(), nil })
	h("GET /api/sync/unsent", func(_ http.ResponseWriter, r *http.Request) (any, error) {
		unsent, err := s.Data.Unsent(r.Context())
		return unsent, dataErr(err)
	})
	h("PUT /api/sync", s.syncConfigure)
	h("POST /api/sync/host", func(_ http.ResponseWriter, r *http.Request) (any, error) {
		var in struct {
			USB bool `json:"usb"`
		}
		if e := decode(r, &in); e != nil {
			return nil, e
		}
		codes, e := s.Data.Host(r.Context(), in.USB)
		if e != nil {
			return nil, badRequest(e.Error())
		}
		s.Data.Soon(s.Ctx)
		return map[string]any{"invites": codes}, nil
	})
	h("POST /api/sync/auto", func(_ http.ResponseWriter, r *http.Request) (any, error) {
		var in struct {
			Auto bool `json:"auto"`
		}
		if err := decode(r, &in); err != nil {
			return nil, err
		}
		status, err := s.Data.SetAuto(in.Auto)
		return status, dataErr(err)
	})
	h("POST /api/sync/run", func(http.ResponseWriter, *http.Request) (any, error) { return s.syncRun("run") })
	h("POST /api/sync/flush", func(http.ResponseWriter, *http.Request) (any, error) { return s.syncRun("flush") })
	h("POST /api/sync/resume", func(http.ResponseWriter, *http.Request) (any, error) { return s.syncRun("resume") })
	h("POST /api/sync/folder/resume", func(http.ResponseWriter, *http.Request) (any, error) { return s.syncRun("resume") })
	h("DELETE /api/sync", func(http.ResponseWriter, *http.Request) (any, error) {
		if err := s.Data.Disconnect(); err != nil {
			return nil, dataErr(err)
		}
		return s.Data.Status(), nil
	})
	s.deviceRoutes(h)
	h("GET /api/mineru", s.mineruStatus)
	h("PUT /api/mineru", s.putMinerU)
	h("POST /api/mineru/test", s.testMinerU)
	h("GET /api/agent/status", func(http.ResponseWriter, *http.Request) (any, error) {
		return map[string]any{"status": s.Agent.Status(), "logs": s.Agent.Logs()}, nil
	})

	mux.HandleFunc("GET /api/events", s.events)
	mux.HandleFunc("GET /files/{rel...}", s.files)
	mux.Handle("/agent/", s.Agent)
	mux.Handle("/api/assistant/", http.StripPrefix("/api/assistant", s.Agent))
	root := http.NewServeMux()
	if s.EmbeddedHost != nil {
		root.Handle("/_ipad/", s.EmbeddedHost)
	}
	// This separate endpoint accepts only board capabilities. A board capability
	// is never accepted as a general application or file-server credential.
	desk := http.NewServeMux()
	desk.HandleFunc("POST /desk/attach", s.attachDesk)
	desk.HandleFunc("POST /desk/tool/{tool}", s.deskTool)
	desk.HandleFunc("POST /desk/app/attach", s.attachApp)
	desk.HandleFunc("POST /desk/app/bind", s.bindApp)
	desk.HandleFunc("POST /desk/app/tool/{tool}", s.appTool)
	root.Handle("/desk/", deskLoopback(desk))
	h("GET /api/desk-bridge/receipts", s.deskReceiptHistory)
	h("GET /api/desk-actions", s.foregroundActions)
	h("POST /api/desk-actions/{id}/{decision}", s.decideAppAction)
	h("GET /api/desk-bridge/sessions", s.deskBridgeSessions)
	h("DELETE /api/desk-bridge/sessions/{id}", s.revokeAppSession)
	h("GET /api/desk-bridge/trust", s.deskTrustSettings)
	h("PUT /api/desk-bridge/trust", s.deskTrustSettings)
	root.Handle("/api/desk-bridge/trust", deskLoopback(s.auth(mux)))
	root.Handle("/", s.auth(mux))
	return root
}

// auth accepts the token as a Bearer header or ?token= (for media players).
func (s *Server) auth(next *http.ServeMux) http.Handler {
	return http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		if r.URL.Path == "/api/health" {
			next.ServeHTTP(w, r)
			return
		}
		tok := strings.TrimPrefix(r.Header.Get("Authorization"), "Bearer ")
		if tok == "" {
			tok = r.URL.Query().Get("token")
		}
		if s.ScheduledToken != "" && subtle.ConstantTimeCompare([]byte(tok), []byte(s.ScheduledToken)) == 1 {
			_, pattern := next.Handler(r)
			if !scheduledRoute(pattern) {
				writeJSON(w, http.StatusForbidden, map[string]string{"error": "scheduled task cannot perform this operation"})
				return
			}
			r = r.WithContext(context.WithValue(r.Context(), scheduledRequestKey{}, true))
		} else if subtle.ConstantTimeCompare([]byte(tok), []byte(s.Token)) != 1 {
			writeJSON(w, http.StatusUnauthorized, map[string]string{"error": "unauthorized"})
			return
		}
		next.ServeHTTP(w, r)
	})
}

type apiError struct {
	Code int
	Msg  string
}

func (e apiError) Error() string { return e.Msg }

type retryableAPIError struct{ apiError }

func badRequest(msg string) error { return apiError{http.StatusBadRequest, msg} }

func writeErr(w http.ResponseWriter, err error) {
	code := http.StatusInternalServerError
	var ae apiError
	var retry retryableAPIError
	var se *sources.Error
	switch {
	case errors.As(err, &retry):
		writeJSON(w, retry.Code, map[string]any{"error": retry.Msg, "retryable": true})
		return
	case errors.As(err, &ae):
		code = ae.Code
	case errors.As(err, &se):
		code = map[string]int{sources.KindAuthRequired: http.StatusUnauthorized, sources.KindInvalid: http.StatusBadRequest,
			sources.KindRateLimited: http.StatusTooManyRequests, sources.KindUnavailable: http.StatusServiceUnavailable}[se.Kind]
		if code == 0 {
			code = http.StatusBadGateway
		}
		writeJSON(w, code, map[string]any{"error": se.Message, "kind": se.Kind})
		return
	case errors.Is(err, sql.ErrNoRows):
		code = http.StatusNotFound
	}
	writeJSON(w, code, map[string]string{"error": err.Error()})
}

func writeJSON(w http.ResponseWriter, code int, v any) {
	w.Header().Set("Content-Type", "application/json; charset=utf-8")
	w.WriteHeader(code)
	json.NewEncoder(w).Encode(v)
}

func decode(r *http.Request, v any) error {
	if err := json.NewDecoder(http.MaxBytesReader(nil, r.Body, 8<<20)).Decode(v); err != nil {
		return badRequest("请求体无效: " + err.Error())
	}
	return nil
}

func ok() map[string]bool { return map[string]bool{"ok": true} }

func (s *Server) health(http.ResponseWriter, *http.Request) (any, error) {
	return s.HealthSnapshot(), nil
}
func (s *Server) HealthSnapshot() map[string]any {
	tools, backend := mediaTools(), pdfBackend()
	if s.Lib.PDF != nil {
		tools["study_pdf"] = true
		backend = "pdfkit"
	}
	if s.Lib.Media != nil {
		tools["native_media"] = true
	}
	return map[string]any{"version": Version, "ffmpeg": s.Lib.Media != nil || asr.HasFFmpeg(), "agent": s.Agent.Status(),
		"sources": s.sourceState(), "library": s.Lib.Root, "media_tools": tools, "pdf_backend": backend}
}

// ---- jobs ----

func (s *Server) removeAsset(_ http.ResponseWriter, r *http.Request) (any, error) {
	ctx, id, kind := r.Context(), r.PathValue("id"), r.PathValue("kind")
	valid := false
	for _, k := range jobs.Kinds {
		valid = valid || k == kind
	}
	if !valid {
		return nil, badRequest("未知类型 " + kind)
	}
	l, err := s.St.Lecture(ctx, id)
	if err != nil {
		return nil, err
	}
	freed, err := s.Jobs.RemoveLectureAsset(ctx, id, kind)
	if errors.Is(err, jobs.ErrJobStillActive) {
		return nil, badRequest(err.Error())
	}
	if err != nil {
		return nil, err
	}
	s.Bus.Publish("lecture_changed", map[string]string{"lecture_id": id, "course_id": l.CourseID})
	return map[string]any{"ok": true, "freed": freed}, nil
}

func (s *Server) enqueue(_ http.ResponseWriter, r *http.Request) (any, error) {
	var in struct {
		LectureIDs []string `json:"lecture_ids"`
		Kinds      []string `json:"kinds"`
	}
	if err := decode(r, &in); err != nil {
		return nil, err
	}
	if len(in.LectureIDs) == 0 || len(in.Kinds) == 0 {
		return nil, badRequest("lecture_ids 和 kinds 不能为空")
	}
	var out []store.Job
	for _, id := range in.LectureIDs {
		js, err := s.Jobs.Enqueue(r.Context(), id, in.Kinds)
		if err != nil {
			return nil, badRequest(err.Error())
		}
		out = append(out, js...)
	}
	return out, nil
}

func (s *Server) jobAction(_ http.ResponseWriter, r *http.Request) (any, error) {
	ctx, id := r.Context(), r.PathValue("id")
	switch r.PathValue("action") {
	case "pause":
		return ok(), s.Jobs.Pause(ctx, id)
	case "resume", "retry":
		return ok(), s.Jobs.Resume(ctx, id)
	case "cancel":
		return ok(), s.Jobs.Cancel(ctx, id)
	}
	return nil, badRequest("未知操作")
}

// ---- notes ----

func (s *Server) putNote(_ http.ResponseWriter, r *http.Request) (any, error) {
	var n store.Note
	if err := decode(r, &n); err != nil {
		return nil, err
	}
	n, err := s.Lib.Courses.SaveNote(r.Context(), n)
	if errors.Is(err, canvaspkg.ErrStudyConflict) {
		return nil, apiError{409, "其他设备已修改此笔记，请另存本机编辑"}
	}
	if err == nil {
		s.notesChanged(n)
	}
	return n, err
}

func (s *Server) notesChanged(n store.Note) {
	s.Bus.Publish("notes_changed", map[string]string{"id": n.ID, "lecture_id": n.LectureID, "course_id": n.CourseID})
	s.knowledgeChanged()
}

func (s *Server) noteDeleted(id string) {
	s.Bus.Publish("notes_changed", map[string]string{"id": id})
	s.knowledgeChanged()
}

// ---- settings & library ----

// ApplySettings pushes persisted settings into running components.
func (s *Server) ApplySettings(ctx context.Context) {
	kv, err := s.St.Settings(ctx)
	if err != nil {
		return
	}
	get := func(k string, v any) bool { raw, ok := kv[k]; return ok && json.Unmarshal(raw, v) == nil }
	var n int64
	if get("download.max_conns", &n) {
		s.Eng.SetMaxConns(int(n))
	}
	if get("download.rate_limit", &n) {
		s.Eng.SetRateLimit(n)
	} else {
		s.Eng.SetRateLimit(0)
	}
	cfg := jobs.Config{}
	if get("download.video_parallel", &n) {
		cfg.VideoParallel = int(n)
	}
	get("download.stream", &cfg.Stream)
	get("transcript.delete_video", &cfg.DeleteVideoAfterTranscript)
	s.Jobs.SetConfig(cfg)
	var pc asr.PoolConfig
	get("asr.disabled", &pc.Disabled)
	get("asr.strategy", &pc.Strategy)
	if get("asr.concurrency", &n) {
		pc.Concurrency = int(n)
	}
	s.Jobs.ASR.SetConfig(pc)
	s.applyLocalASR(ctx)
	var folder string
	get(recordingFolderSetting, &folder)
	s.Lib.Courses.SetRecordingFolder(folder)
	var tpl coursepkg.Templates
	if get("library.templates", &tpl) {
		s.Lib.Courses.SetTemplates(tpl)
	}
}

func (s *Server) putSettings(_ http.ResponseWriter, r *http.Request) (any, error) {
	var kv map[string]json.RawMessage
	if err := decode(r, &kv); err != nil {
		return nil, err
	}
	if _, ok := kv[recordingFolderSetting]; ok {
		return nil, badRequest("录像文件夹只能在设置中选择")
	}
	if err := s.St.PutSettings(r.Context(), kv); err != nil {
		return nil, badRequest(err.Error())
	}
	s.ApplySettings(r.Context())
	if _, ok := kv["knowledge.scope"]; ok {
		s.refreshKnowledgeExports()
	}
	s.Bus.Publish("settings_changed", kv)
	return s.St.Settings(r.Context())
}

func (s *Server) library(_ http.ResponseWriter, r *http.Request) (any, error) {
	st, err := s.St.Stats(r.Context())
	return map[string]any{"root": s.Lib.Root, "stats": st}, err
}

func (s *Server) files(w http.ResponseWriter, r *http.Request) {
	if isScheduled(r.Context()) {
		if !s.serveCourseImage(w, r, r.PathValue("rel")) {
			http.NotFound(w, r)
		}
		return
	}
	rel := path.Clean("/" + r.PathValue("rel"))
	if first, _, _ := strings.Cut(strings.TrimPrefix(rel, "/"), "/"); first == ".course-material-batches" || first == ".mirror-journal" {
		http.NotFound(w, r)
		return
	}
	name := strings.TrimPrefix(rel, "/")
	if strings.Contains(rel, "/canvas-material-receipts/") || strings.HasSuffix(rel, "/canvas-material-receipts") {
		http.NotFound(w, r)
		return
	}
	for _, open := range []func(string) (*os.File, bool, error){s.Lib.OpenSpaceFile, s.Lib.OpenDerivedMaterial} {
		if file, handled, err := open(name); handled {
			if errors.Is(err, os.ErrNotExist) {
				file, err = s.Lib.Courses.OpenFormerCourseware(r.Context(), name)
			}
			if err != nil {
				http.NotFound(w, r)
				return
			}
			defer file.Close()
			info, err := file.Stat()
			if err != nil {
				http.NotFound(w, r)
				return
			}
			serveContent(w, r, info.Name(), info.ModTime(), file)
			return
		}
	}
	abs := s.Lib.Boards.Abs(name)
	if !strings.HasPrefix(abs, filepath.Clean(s.Lib.Root)+string(filepath.Separator)) {
		http.NotFound(w, r)
		return
	}
	if strings.HasSuffix(strings.ToLower(abs), ".db") || strings.Contains(strings.ToLower(abs), ".db-") || strings.Contains(abs, "library.db") {
		http.NotFound(w, r)
		return
	}
	if _, err := os.Lstat(abs); os.IsNotExist(err) {
		if f, err := s.Lib.Courses.OpenFormerCourseware(r.Context(), strings.TrimPrefix(rel, "/")); err == nil {
			defer f.Close()
			if info, err := f.Stat(); err == nil {
				serveContent(w, r, info.Name(), info.ModTime(), f)
				return
			}
		}
	}
	serveFile(w, r, abs)
}

var windowsPDFReady = sync.OnceValue(func() bool {
	exe, err := os.Executable()
	if err != nil {
		return false
	}
	ctx, cancel := context.WithTimeout(context.Background(), 8*time.Second)
	defer cancel()
	helper := filepath.Join(filepath.Dir(exe), "pdf-notes", "coursive-pdf-notes.exe")
	return exec.CommandContext(ctx, helper, "probe").Run() == nil
})

// mediaTools reports executables available to the same process that runs jobs.
// On Windows the bundled PDF helper must also load its renderer.
func mediaTools() map[string]bool {
	exe, _ := os.Executable()
	return mediaToolsAt(exe)
}

func mediaToolsAt(exe string) map[string]bool {
	tools := make(map[string]bool)
	for _, name := range []string{"ffmpeg", "ffprobe", "pdfinfo", "pdftoppm", "pdftotext"} {
		_, err := exec.LookPath(name)
		tools[name] = err == nil
	}
	tools["study_pdf"] = false
	switch pdfBackend() {
	case "pdfium":
		tools["study_pdf"] = windowsPDFReady()
	case "pdfkit":
		if exe != "" {
			_, err := exec.LookPath(filepath.Join(filepath.Dir(exe), "coursive-study-pdf"))
			tools["study_pdf"] = err == nil
		}
	case "poppler":
		tools["study_pdf"] = tools["pdfinfo"] && tools["pdftoppm"] && tools["pdftotext"]
	}
	return tools
}

func pdfBackend() string {
	switch runtime.GOOS {
	case "darwin":
		return "pdfkit"
	case "windows":
		return "pdfium"
	case "linux":
		return "poppler"
	default:
		return "unsupported"
	}
}
