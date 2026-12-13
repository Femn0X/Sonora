import {
  LocalDb,
  type ProjectMeta,
  type ProjectRecord,
} from "./localDb";

/**
 * Higher-level repository for browser-local projects.
 * Keeps project persistence separate from the IndexedDB implementation.
 */
export class LocalProjectRepository {
  constructor(private readonly db: LocalDb) {}

  async saveProject(record: ProjectRecord): Promise<void> {
    return this.db.putProject(record);
  }

  async getProject(id: string): Promise<ProjectRecord | null> {
    return this.db.getProject(id);
  }

  async listProjects(): Promise<ProjectMeta[]> {
    return this.db.listProjects();
  }

  async deleteProject(id: string): Promise<void> {
    return this.db.deleteProject(id);
  }
}
